// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable, Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {SignatureChecker} from "@openzeppelin/contracts/utils/cryptography/SignatureChecker.sol";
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
/// - Claims are EIP-712 signed by the configured server signer, which may be a key
///   or an ERC-1271 contract such as a Safe. The signing domain is readable through
///   ERC-5267 (`eip712Domain`). The caller cannot supply a price, balance, or decision that differs from the signature.
/// - A signed "complete" either completes the job or reverts. Only a signed "reject"
///   rejects it, so a rule that fails today never destroys a payout that is still due.
/// - The signed micro-USDC amount must equal the escrowed budget that will be paid.
/// - Nonces and idempotency keys are single-use.
/// - 1 Silver = 5000 micro-USDC. The golden_cases.lua drift value of 1000
///   micro-USDC is rejected.
/// - Silver amounts are whole units. micro-USDC must equal silver * 5000.
/// - Fee cap is 500 bps. feeBps is only checked: no fee is taken from the escrow.
/// - Payouts are capped at 20,000 Silver (100 USDC) per player per UTC day. In-game and
///   real-world settlements share that cap, because both pay USDC from the escrow.
/// - A signed complete must name a player.
/// - The underground broker is in-game cash only and cannot settle in the real world.
/// - Base mainnet (8453), Ethereum mainnet (1), Base Sepolia (84532), and local
///   Foundry chain (31337) are allowed. Signed chainId must match block.chainid.
contract MeshukaEvaluator is Ownable2Step, EIP712 {
    uint256 public constant MICRO_USDC_PER_SILVER = 5000;
    uint256 public constant GOLDEN_CASES_DRIFT_MICRO_USDC = 1000;
    uint256 public constant MAX_FEE_BPS = 500;
    uint256 public constant PLAYER_DAILY_CASHOUT_CAP_SILVER = 20_000;
    uint256 public constant DAILY_GLOBAL_CAP_MICRO_USDC = 1_000_000_000; // 1,000 USDC / UTC day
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
        "Verdict(address kernel,uint256 jobId,bytes32 deliverable,uint8 decision,address provider,address player,uint256 silverAmount,uint256 microUsdcPerSilver,uint256 microUsdcAmount,uint16 feeBps,uint8 channel,uint8 settlement,uint256 nonce,bytes32 idempotencyKey,uint256 expiry,uint256 chainId)"
    );

    struct Verdict {
        address kernel;
        uint256 jobId;
        bytes32 deliverable;
        uint8 decision;
        address provider;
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
    address public immutable initializer;
    address public serverSigner;
    /// @notice Only client whose jobs can be judged. Zero allows any client.
    address public allowedClient;
    /// @notice True once allowedClient was chosen, after which only the owner can change it.
    bool public allowedClientBound;

    mapping(uint256 => uint8) public jobVerdict;
    mapping(uint256 => bytes32) public jobVerdictHash;
    mapping(uint256 => bool) public nonceUsed;
    mapping(bytes32 => bool) public idempotencyUsed;
    /// @notice Silver paid out per player and UTC day, in-game and real-world together.
    mapping(address => mapping(uint256 => uint256)) public cashedOutSilver;
    mapping(uint256 => uint256) public dailyGlobalMicroUsdc;

    event ServerSignerUpdated(address indexed previousSigner, address indexed newSigner);
    event AllowedClientUpdated(address indexed previousClient, address indexed newClient);
    event VerdictRecorded(uint256 indexed jobId, uint8 verdict, bytes32 verdictHash, bytes32 reason);

    error ZeroAddress();
    error InvalidKernel();
    error BadSignature();
    error ExpiredVerdict();
    error WrongKernel();
    error WrongChain();
    error UnsupportedChain();
    error Replay();
    error DeliverableMismatch();
    error NotEvaluator();
    error UnauthorizedClient();
    error WrongStatus();
    error AlreadyEvaluated();
    error PolicyViolation();
    error AmountMismatch(uint256 budget, uint256 signedAmount);
    error DailyCapExceeded(uint256 remainingSilver);
    error GlobalDailyCapExceeded(uint256 remainingMicroUsdc);
    error RenounceDisabled();
    error AlreadyBound();
    error NotInitializer();

    constructor(IERC8183 kernel_, address serverSigner_, address initialOwner_)
        Ownable(initialOwner_)
        EIP712("MeshukaVerdict", "1")
    {
        _requireSupportedChain();
        if (address(kernel_) == address(0) || serverSigner_ == address(0) || initialOwner_ == address(0)) {
            revert ZeroAddress();
        }
        if (address(kernel_).code.length == 0) revert InvalidKernel();
        kernel = kernel_;
        initializer = msg.sender;
        serverSigner = serverSigner_;
    }

    /// @notice One-time binding for DeployAcp to pin allowedClient while owner() is already admin.
    /// @dev Stays used up even if the owner later clears allowedClient, so the deployer keeps no power.
    function bindAllowedClient(address client_) external {
        if (msg.sender != initializer && msg.sender != owner()) revert NotInitializer();
        if (allowedClientBound) revert AlreadyBound();
        if (client_ == address(0)) revert ZeroAddress();
        allowedClientBound = true;
        allowedClient = client_;
        emit AllowedClientUpdated(address(0), client_);
    }

    function setAllowedClient(address newClient) external onlyOwner {
        emit AllowedClientUpdated(allowedClient, newClient);
        allowedClientBound = true;
        allowedClient = newClient;
    }

    function setServerSigner(address newSigner) external onlyOwner {
        if (newSigner == address(0)) revert ZeroAddress();
        emit ServerSignerUpdated(serverSigner, newSigner);
        serverSigner = newSigner;
    }

    /// @dev Without an owner the signer could never be rotated, so renouncing is off.
    function renounceOwnership() public view override onlyOwner {
        revert RenounceDisabled();
    }

    function domainSeparator() public view returns (bytes32) {
        return _domainSeparatorV4();
    }

    function hashVerdict(Verdict calldata v) public view returns (bytes32) {
        bytes32 structHash = keccak256(
            abi.encode(
                VERDICT_TYPEHASH,
                v.kernel,
                v.jobId,
                v.deliverable,
                v.decision,
                v.provider,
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
        return _hashTypedDataV4(structHash);
    }

    /// @notice Submit a server-signed verdict. A signed complete that passes every rule
    ///         calls kernel.complete; a signed reject calls kernel.reject. Anything else
    ///         reverts, changes nothing, and does not use up the nonce, so the same
    ///         verdict can be sent again (for example after the daily cap resets).
    function evaluate(Verdict calldata v, bytes calldata signature) external returns (uint8 verdict) {
        _requireSupportedChain();
        if (v.chainId != block.chainid) revert WrongChain();
        if (v.kernel != address(kernel)) revert WrongKernel();
        if (block.timestamp > v.expiry) revert ExpiredVerdict();

        bytes32 digest = hashVerdict(v);
        if (!SignatureChecker.isValidSignatureNowCalldata(serverSigner, digest, signature)) revert BadSignature();

        if (nonceUsed[v.nonce] || idempotencyUsed[v.idempotencyKey]) revert Replay();

        IERC8183.Job memory job = kernel.getJob(v.jobId);
        if (job.evaluator != address(this)) revert NotEvaluator();
        if (allowedClient != address(0) && job.client != allowedClient) revert UnauthorizedClient();
        if (jobVerdict[v.jobId] != VERDICT_NONE) revert AlreadyEvaluated();

        bool submitted = job.status == IERC8183.JobStatus.Submitted;
        bool funded = job.status == IERC8183.JobStatus.Funded;
        if (!submitted && !funded) revert WrongStatus();
        if (submitted && v.deliverable != job.deliverable) revert DeliverableMismatch();

        nonceUsed[v.nonce] = true;
        idempotencyUsed[v.idempotencyKey] = true;

        if (v.decision == DECISION_COMPLETE) {
            if (!submitted) revert WrongStatus();
            _checkPolicy(v, job);
            uint256 day = block.timestamp / 1 days;
            dailyGlobalMicroUsdc[day] += v.microUsdcAmount;
            cashedOutSilver[v.player][day] += v.silverAmount;
            jobVerdict[v.jobId] = VERDICT_COMPLETE;
            jobVerdictHash[v.jobId] = digest;
            emit VerdictRecorded(v.jobId, VERDICT_COMPLETE, digest, digest);
            kernel.complete(v.jobId, digest, "");
            return VERDICT_COMPLETE;
        }
        if (v.decision != DECISION_REJECT || v.provider != job.provider) revert PolicyViolation();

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

    /// @notice Silver paid out for a player on that UTC day, in-game and real-world together.
    function dailyCashedOut(address player, uint256 timestamp) external view returns (uint256) {
        return cashedOutSilver[player][timestamp / 1 days];
    }

    function dailyGlobalPayout(uint256 timestamp) external view returns (uint256) {
        return dailyGlobalMicroUsdc[timestamp / 1 days];
    }

    /// @dev Rules for a signed complete. Reverts on the first one that fails.
    function _checkPolicy(Verdict calldata v, IERC8183.Job memory job) internal view {
        if (v.provider == address(0) || v.provider != job.provider) revert PolicyViolation();
        if (v.player == address(0)) revert PolicyViolation();
        if (v.microUsdcPerSilver != MICRO_USDC_PER_SILVER) revert PolicyViolation();
        if (v.silverAmount == 0 || v.silverAmount > type(uint256).max / MICRO_USDC_PER_SILVER) revert PolicyViolation();
        if (v.microUsdcAmount != v.silverAmount * MICRO_USDC_PER_SILVER) revert PolicyViolation();
        if (v.feeBps > MAX_FEE_BPS) revert PolicyViolation();
        if (v.channel != CHANNEL_STANDARD && v.channel != CHANNEL_BROKER) revert PolicyViolation();
        if (v.settlement != SETTLEMENT_IN_GAME && v.settlement != SETTLEMENT_REAL_WORLD) revert PolicyViolation();
        if (v.channel == CHANNEL_BROKER && v.settlement == SETTLEMENT_REAL_WORLD) revert PolicyViolation();
        if (v.microUsdcAmount != job.budget) revert AmountMismatch(job.budget, v.microUsdcAmount);

        uint256 day = block.timestamp / 1 days;
        uint256 remaining = PLAYER_DAILY_CASHOUT_CAP_SILVER - cashedOutSilver[v.player][day];
        if (v.silverAmount > remaining) revert DailyCapExceeded(remaining);

        uint256 globalRemaining = DAILY_GLOBAL_CAP_MICRO_USDC - dailyGlobalMicroUsdc[day];
        if (v.microUsdcAmount > globalRemaining) revert GlobalDailyCapExceeded(globalRemaining);
    }

    function _requireSupportedChain() internal view {
        uint256 id = block.chainid;
        if (
            id != BASE_MAINNET_CHAIN_ID && id != BASE_SEPOLIA_CHAIN_ID && id != ETHEREUM_MAINNET_CHAIN_ID
                && id != LOCAL_FOUNDRY_CHAIN_ID
        ) revert UnsupportedChain();
    }
}
