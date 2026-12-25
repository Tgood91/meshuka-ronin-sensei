// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC8183} from "./interfaces/IERC8183.sol";

/// @title MeshukaEvaluator
/// @notice ACP / ERC-8183 evaluator for Stampede City, YYC Edition (Calgary GTA).
///         The evaluator is the only role that may complete or reject a submitted
///         job. This contract is that evaluator: it checks a server-signed verdict
///         and then calls complete or reject on the job kernel.
///
///         This is a local implementation. The ERC-XXXX v2 package mentioned as
///         attached to an earlier build was not found on disk or in Tgood91's
///         public repositories, so this contract does not reproduce that package.
///
///         This contract is not an ERC-8004 identity registry and does not mint
///         an identity NFT.
///
/// Verdict rules encoded here:
/// - Claims are EIP-712 signed by the configured server signer. The caller
///   cannot supply a price, balance, or decision that differs from the signature.
/// - Nonces and idempotency keys are single-use.
/// - 1 Silver = 5000 micro-USDC. The golden_cases.lua drift value of 1000
///   micro-USDC is rejected.
/// - Silver amounts are whole units. micro-USDC must equal silver * 5000.
/// - Fee cap is 500 bps.
/// - A real-world cash-out is capped at 20,000 Silver per player per UTC day.
/// - The underground broker is in-game cash only and cannot settle in the real world.
/// - Intended network is Base Sepolia (84532). Base mainnet (8453) and Ethereum
///   mainnet (1) are refused. Local Foundry chain 31337 is allowed for tests.
contract MeshukaEvaluator {
    uint256 public constant MICRO_USDC_PER_SILVER = 5000;
    uint256 public constant GOLDEN_CASES_DRIFT_MICRO_USDC = 1000;
    uint256 public constant MAX_FEE_BPS = 500;
    uint256 public constant PLAYER_DAILY_CASHOUT_CAP_SILVER = 20_000;
    uint256 public constant BASE_SEPOLIA_CHAIN_ID = 84532;
    uint256 public constant BASE_MAINNET_CHAIN_ID = 8453;
    uint256 public constant ETHEREUM_MAINNET_CHAIN_ID = 1;
    uint256 public constant LOCAL_FOUNDRY_CHAIN_ID = 31337;

    uint8 public constant DECISION_COMPLETE = 1;
    uint8 public constant DECISION_REJECT = 2;

    uint8 public constant CHANNEL_STANDARD = 0;
    uint8 public constant CHANNEL_BROKER = 1;

    uint8 public constant SETTLEMENT_IN_GAME = 0;
    uint8 public constant SETTLEMENT_REAL_WORLD = 1;

    uint8 public constant VERDICT_NONE = 0;
    uint8 public constant VERDICT_COMPLETE = 1;
    uint8 public constant VERDICT_REJECT = 2;

    bytes32 public constant VERDICT_TYPEHASH = keccak256(
        "Verdict(address kernel,uint256 jobId,bytes32 deliverable,uint8 decision,address player,uint256 silverAmount,uint256 microUsdcPerSilver,uint256 microUsdcAmount,uint16 feeBps,uint8 channel,uint8 settlement,uint256 nonce,bytes32 idempotencyKey,uint256 expiry,uint256 chainId)"
    );
    bytes32 private constant DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");

    struct Verdict {
        address kernel;
        uint256 jobId;
        bytes32 deliverable;
        uint8 decision;
        address player;
        uint256 silverAmount;
        uint256 microUsdcPerSilver;
        uint256 microUsdcAmount;
        uint16 feeBps;
        uint8 channel;
        uint8 settlement;
        uint256 nonce;
        bytes32 idempotencyKey;
        uint256 expiry;
        uint256 chainId;
    }

    IERC8183 public immutable kernel;
    address public owner;
    address public serverSigner;

    mapping(uint256 => uint8) public jobVerdict;
    mapping(uint256 => bytes32) public jobVerdictHash;
    mapping(uint256 => bool) public nonceUsed;
    mapping(bytes32 => bool) public idempotencyUsed;
    mapping(address => mapping(uint256 => uint256)) public cashedOutSilver;

    event ServerSignerUpdated(address indexed previousSigner, address indexed newSigner);
    event VerdictRecorded(uint256 indexed jobId, uint8 verdict, bytes32 verdictHash, bytes32 reason);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    error NotOwner();
    error ZeroAddress();
    error BadSignature();
    error ExpiredVerdict();
    error WrongKernel();
    error WrongChain();
    error MainnetRefused();
    error Replay();
    error DeliverableMismatch();
    error NotEvaluator();
    error WrongStatus();
    error AlreadyEvaluated();

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    constructor(IERC8183 kernel_, address serverSigner_) {
        if (address(kernel_) == address(0) || serverSigner_ == address(0)) revert ZeroAddress();
        kernel = kernel_;
        owner = msg.sender;
        serverSigner = serverSigner_;
    }

    function setServerSigner(address newSigner) external onlyOwner {
        if (newSigner == address(0)) revert ZeroAddress();
        emit ServerSignerUpdated(serverSigner, newSigner);
        serverSigner = newSigner;
    }

    function transferOwnership(address newOwner) external onlyOwner {
        if (newOwner == address(0)) revert ZeroAddress();
        emit OwnershipTransferred(owner, newOwner);
        owner = newOwner;
    }

    function domainSeparator() public view returns (bytes32) {
        return keccak256(
            abi.encode(
                DOMAIN_TYPEHASH,
                keccak256(bytes("MeshukaVerdict")),
                keccak256(bytes("1")),
                block.chainid,
                address(this)
            )
        );
    }

    function hashVerdict(Verdict calldata v) public view returns (bytes32) {
        bytes32 structHash = keccak256(
            abi.encode(
                VERDICT_TYPEHASH,
                v.kernel,
                v.jobId,
                v.deliverable,
                v.decision,
                v.player,
                v.silverAmount,
                v.microUsdcPerSilver,
                v.microUsdcAmount,
                v.feeBps,
                v.channel,
                v.settlement,
                v.nonce,
                v.idempotencyKey,
                v.expiry,
                v.chainId
            )
        );
        return keccak256(abi.encodePacked("\x19\x01", domainSeparator(), structHash));
    }

    /// @notice Submit a server-signed verdict. On a passing complete decision the
    ///         evaluator calls kernel.complete. On a signed reject, or a signed
    ///         verdict that fails a security rule, the evaluator calls kernel.reject.
    ///         Invalid signatures, replays, and wrong-chain claims revert and do
    ///         not change the job.
    function evaluate(Verdict calldata v, bytes calldata signature) external returns (uint8 verdict) {
        _refuseMainnet();
        if (v.chainId != block.chainid) revert WrongChain();
        if (v.kernel != address(kernel)) revert WrongKernel();
        if (block.timestamp > v.expiry) revert ExpiredVerdict();

        bytes32 digest = hashVerdict(v);
        if (_recover(digest, signature) != serverSigner) revert BadSignature();

        if (nonceUsed[v.nonce] || idempotencyUsed[v.idempotencyKey]) revert Replay();

        IERC8183.Job memory job = kernel.getJob(v.jobId);
        if (job.evaluator != address(this)) revert NotEvaluator();
        if (jobVerdict[v.jobId] != VERDICT_NONE) revert AlreadyEvaluated();

        bool submitted = job.status == IERC8183.JobStatus.Submitted;
        bool funded = job.status == IERC8183.JobStatus.Funded;
        if (!submitted && !funded) revert WrongStatus();
        if (submitted && v.deliverable != job.deliverable) revert DeliverableMismatch();

        nonceUsed[v.nonce] = true;
        idempotencyUsed[v.idempotencyKey] = true;

        bool policyOk = _policyPasses(v);
        bool wantsComplete = v.decision == DECISION_COMPLETE && policyOk;

        if (wantsComplete && !submitted) revert WrongStatus();

        if (wantsComplete) {
            if (v.settlement == SETTLEMENT_REAL_WORLD) {
                uint256 day = block.timestamp / 1 days;
                cashedOutSilver[v.player][day] += v.silverAmount;
            }
            jobVerdict[v.jobId] = VERDICT_COMPLETE;
            jobVerdictHash[v.jobId] = digest;
            emit VerdictRecorded(v.jobId, VERDICT_COMPLETE, digest, digest);
            kernel.complete(v.jobId, digest, "");
            return VERDICT_COMPLETE;
        }

        jobVerdict[v.jobId] = VERDICT_REJECT;
        jobVerdictHash[v.jobId] = digest;
        emit VerdictRecorded(v.jobId, VERDICT_REJECT, digest, digest);
        kernel.reject(v.jobId, digest, "");
        return VERDICT_REJECT;
    }

    function completionApproved(uint256 jobId) external view returns (bool) {
        return jobVerdict[jobId] == VERDICT_COMPLETE;
    }

    function rejectionApproved(uint256 jobId) external view returns (bool) {
        return jobVerdict[jobId] == VERDICT_REJECT;
    }

    function dailyCashedOut(address player, uint256 timestamp) external view returns (uint256) {
        return cashedOutSilver[player][timestamp / 1 days];
    }

    function _policyPasses(Verdict calldata v) internal view returns (bool) {
        if (v.decision != DECISION_COMPLETE && v.decision != DECISION_REJECT) return false;
        if (v.decision == DECISION_REJECT) return true;

        if (v.microUsdcPerSilver != MICRO_USDC_PER_SILVER) return false;
        if (v.microUsdcPerSilver == GOLDEN_CASES_DRIFT_MICRO_USDC) return false;
        if (v.silverAmount > type(uint256).max / MICRO_USDC_PER_SILVER) return false;
        if (v.microUsdcAmount != v.silverAmount * MICRO_USDC_PER_SILVER) return false;
        if (v.feeBps > MAX_FEE_BPS) return false;
        if (v.channel != CHANNEL_STANDARD && v.channel != CHANNEL_BROKER) return false;
        if (v.settlement != SETTLEMENT_IN_GAME && v.settlement != SETTLEMENT_REAL_WORLD) return false;
        if (v.channel == CHANNEL_BROKER && v.settlement == SETTLEMENT_REAL_WORLD) return false;

        if (v.settlement == SETTLEMENT_REAL_WORLD) {
            if (v.player == address(0)) return false;
            uint256 day = block.timestamp / 1 days;
            uint256 already = cashedOutSilver[v.player][day];
            if (v.silverAmount > PLAYER_DAILY_CASHOUT_CAP_SILVER) return false;
            if (already > PLAYER_DAILY_CASHOUT_CAP_SILVER - v.silverAmount) return false;
        }
        return true;
    }

    function _refuseMainnet() internal view {
        if (block.chainid == BASE_MAINNET_CHAIN_ID || block.chainid == ETHEREUM_MAINNET_CHAIN_ID) {
            revert MainnetRefused();
        }
    }

    function _recover(bytes32 digest, bytes calldata signature) internal pure returns (address) {
        if (signature.length != 65) revert BadSignature();
        bytes32 r;
        bytes32 s;
        uint8 vv;
        assembly {
            r := calldataload(signature.offset)
            s := calldataload(add(signature.offset, 32))
            vv := byte(0, calldataload(add(signature.offset, 64)))
        }
        if (vv < 27) vv += 27;
        if (vv != 27 && vv != 28) revert BadSignature();
        // Reject high-s malleability.
        if (uint256(s) > 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0) {
            revert BadSignature();
        }
        address signer = ecrecover(digest, vv, r, s);
        if (signer == address(0)) revert BadSignature();
        return signer;
    }
}
