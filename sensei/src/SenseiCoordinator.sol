// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable, Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IERC8183Client} from "./interfaces/IERC8183Client.sol";

/// @title SenseiCoordinator
/// @notice Sensei is the ACP / ERC-8183 client that joins Ronin and Meshuka.
///
///         After a Ronin epoch, Sensei opens a job on the ERC-8183 kernel whose
///         deliverable is that epoch record:
///           client    = Sensei (this contract, because it calls createJob)
///           provider  = the configured Ronin address
///           evaluator = the configured Meshuka evaluator
///
///         Sensei stores the expected epoch, chain id, and epoch-record hash for
///         each job it opens, so the deliverable Ronin submits on the kernel can
///         be checked against the expected record.
///
///         Sensei never completes a job and never rejects a submitted job.
///         Only the evaluator (Meshuka) may complete or reject a submitted job.
///         Sensei may reject a job only while it is still Open, matching the
///         kernel's client rule.
///
///         The earlier off-kernel review record (request / submit / close) is
///         replaced by this job flow. The kernel job is now the review.
///
///         Refunds from rejected or expired jobs come back to this contract. The
///         owner takes tokens out with `withdraw`.
///
///         Sensei is not an ERC-8004 identity NFT. Swaps and broadcasts stay
///         disabled.
contract SenseiCoordinator is Ownable2Step {
    using SafeERC20 for IERC20;

    struct EpochJob {
        uint256 jobId;
        uint256 epoch;
        uint256 chainId;
        bytes32 recordHash;
        address provider;
        address evaluator;
        address requester;
        uint64 openedAt;
    }

    uint256 public constant BASE_CHAIN_ID = 8453;
    uint256 public constant MONAD_CHAIN_ID = 143;
    uint256 public constant BNB_CHAIN_ID = 56;
    uint256 public constant EPOCHS_PER_DAY = 6;
    uint256 public constant BASE_SWAP_SIZE_CENTS = 10;
    uint256 public constant DEFAULT_JOB_DURATION = 1 days;

    bool public constant SWAPS_ENABLED = false;
    bool public constant BROADCAST_ENABLED = false;

    IERC8183Client public kernel;
    address public roninProvider;
    address public meshukaEvaluator;
    /// @notice Optional ERC-8183 hook passed to createJob (for example Meshuka's verdict hook).
    address public jobHook;
    /// @notice Escrow token. Must be the kernel's payment token before a job can be funded.
    IERC20 public paymentToken;

    mapping(uint256 => EpochJob) private _epochJobs;
    /// @notice Job id opened for keccak256(epoch, chainId, recordHash), or 0.
    mapping(bytes32 => uint256) public jobForRecord;
    /// @notice Set once the first job is opened. Job ids belong to one kernel, so it is then fixed.
    bool public kernelLocked;

    event KernelSet(address indexed kernel);
    event RoninProviderSet(address indexed provider);
    event MeshukaEvaluatorSet(address indexed evaluator);
    event JobHookSet(address indexed hook);
    event PaymentTokenSet(address indexed token);
    event EpochJobOpened(
        uint256 indexed jobId,
        uint256 indexed epoch,
        uint256 chainId,
        bytes32 recordHash,
        address indexed provider,
        address evaluator
    );
    event EpochJobFunded(uint256 indexed jobId, uint256 budget);
    event OpenEpochJobRejected(uint256 indexed jobId, bytes32 reason);
    event Withdrawn(address indexed token, address indexed to, uint256 amount);

    error ZeroAddress();
    error BadEpoch();
    error BadChain();
    error EmptyRecord();
    error KernelUnset();
    error ProviderUnset();
    error EvaluatorUnset();
    error PaymentTokenUnset();
    error ZeroBudget();
    error DuplicateRecord(uint256 existingJobId);
    error UnknownJob();
    error NotOpen();
    error KernelLocked();
    error RenounceDisabled();

    constructor(address kernel_, address roninProvider_, address meshukaEvaluator_) Ownable(msg.sender) {
        if (kernel_ != address(0)) {
            kernel = IERC8183Client(kernel_);
            emit KernelSet(kernel_);
        }
        if (roninProvider_ != address(0)) {
            roninProvider = roninProvider_;
            emit RoninProviderSet(roninProvider_);
        }
        if (meshukaEvaluator_ != address(0)) {
            meshukaEvaluator = meshukaEvaluator_;
            emit MeshukaEvaluatorSet(meshukaEvaluator_);
        }
    }

    /// @dev Without an owner the tokens held here would be stuck, so renouncing is off.
    function renounceOwnership() public view override onlyOwner {
        revert RenounceDisabled();
    }

    /// @notice Take tokens out of Sensei, such as refunds from rejected or expired jobs.
    function withdraw(IERC20 token, address to, uint256 amount) external onlyOwner {
        if (to == address(0)) revert ZeroAddress();
        token.safeTransfer(to, amount);
        emit Withdrawn(address(token), to, amount);
    }

    function setKernel(address kernel_) external onlyOwner {
        if (kernelLocked) revert KernelLocked();
        if (kernel_ == address(0)) revert ZeroAddress();
        kernel = IERC8183Client(kernel_);
        emit KernelSet(kernel_);
    }

    function setRoninProvider(address provider) external onlyOwner {
        if (provider == address(0)) revert ZeroAddress();
        roninProvider = provider;
        emit RoninProviderSet(provider);
    }

    function setMeshukaEvaluator(address evaluator) external onlyOwner {
        if (evaluator == address(0)) revert ZeroAddress();
        meshukaEvaluator = evaluator;
        emit MeshukaEvaluatorSet(evaluator);
    }

    function setJobHook(address hook) external onlyOwner {
        jobHook = hook;
        emit JobHookSet(hook);
    }

    function setPaymentToken(address token) external onlyOwner {
        if (token == address(0)) revert ZeroAddress();
        paymentToken = IERC20(token);
        emit PaymentTokenSet(token);
    }

    /// @notice Open an ERC-8183 job for one Ronin epoch record, expiring after DEFAULT_JOB_DURATION.
    function openEpochJob(uint256 epoch, uint256 chainId, bytes32 recordHash) external returns (uint256 jobId) {
        return _openEpochJob(epoch, chainId, recordHash, block.timestamp + DEFAULT_JOB_DURATION);
    }

    /// @notice Open an ERC-8183 job for one Ronin epoch record with an explicit expiry.
    /// @dev Epochs are 1 through 6. Chains are Base, Monad, and BNB Chain.
    ///      The same epoch, chain, and record hash can have one live or completed job.
    ///      It can be opened again only after that job was rejected or expired.
    function openEpochJob(uint256 epoch, uint256 chainId, bytes32 recordHash, uint256 expiredAt)
        external
        returns (uint256 jobId)
    {
        return _openEpochJob(epoch, chainId, recordHash, expiredAt);
    }

    function _openEpochJob(uint256 epoch, uint256 chainId, bytes32 recordHash, uint256 expiredAt)
        internal
        onlyOwner
        returns (uint256 jobId)
    {
        if (address(kernel) == address(0)) revert KernelUnset();
        if (roninProvider == address(0)) revert ProviderUnset();
        if (meshukaEvaluator == address(0)) revert EvaluatorUnset();
        if (epoch == 0 || epoch > EPOCHS_PER_DAY) revert BadEpoch();
        if (chainId != BASE_CHAIN_ID && chainId != MONAD_CHAIN_ID && chainId != BNB_CHAIN_ID) revert BadChain();
        if (recordHash == bytes32(0)) revert EmptyRecord();

        bytes32 key = recordKey(epoch, chainId, recordHash);
        uint256 existing = jobForRecord[key];
        if (existing != 0) {
            IERC8183Client.JobStatus status = kernel.getJob(existing).status;
            if (status != IERC8183Client.JobStatus.Rejected && status != IERC8183Client.JobStatus.Expired) {
                revert DuplicateRecord(existing);
            }
        }

        jobId = kernel.createJob(
            roninProvider,
            meshukaEvaluator,
            expiredAt,
            string.concat(
                "Sensei epoch review: epoch ",
                _toString(epoch),
                ", chain ",
                _toString(chainId),
                ", record ",
                _toHex(recordHash)
            ),
            jobHook
        );

        kernelLocked = true;
        jobForRecord[key] = jobId;
        _epochJobs[jobId] = EpochJob({
            jobId: jobId,
            epoch: epoch,
            chainId: chainId,
            recordHash: recordHash,
            provider: roninProvider,
            evaluator: meshukaEvaluator,
            requester: msg.sender,
            openedAt: uint64(block.timestamp)
        });

        emit EpochJobOpened(jobId, epoch, chainId, recordHash, roninProvider, meshukaEvaluator);
    }

    /// @notice As the job client, set the budget and fund an Open epoch job.
    /// @dev The escrow token is pulled from Sensei, so Sensei must hold it.
    function fundEpochJob(uint256 jobId, uint256 budget) external onlyOwner {
        if (_epochJobs[jobId].jobId == 0) revert UnknownJob();
        if (address(paymentToken) == address(0)) revert PaymentTokenUnset();
        if (budget == 0) revert ZeroBudget();

        kernel.setBudget(jobId, budget, "");
        paymentToken.forceApprove(address(kernel), budget);
        kernel.fund(jobId, budget, "");
        emit EpochJobFunded(jobId, budget);
    }

    /// @notice As the job client, reject an epoch job that is still Open.
    /// @dev Reverts once the job is Funded or Submitted. After that only the
    ///      evaluator may reject, and only the evaluator may complete.
    function rejectOpenEpochJob(uint256 jobId, bytes32 reason) external onlyOwner {
        if (_epochJobs[jobId].jobId == 0) revert UnknownJob();
        if (kernel.getJob(jobId).status != IERC8183Client.JobStatus.Open) revert NotOpen();
        kernel.reject(jobId, reason, "");
        emit OpenEpochJobRejected(jobId, reason);
    }

    function getEpochJob(uint256 jobId) external view returns (EpochJob memory epochJob) {
        epochJob = _epochJobs[jobId];
        if (epochJob.jobId == 0) revert UnknownJob();
    }

    /// @notice Current kernel status of an epoch job Sensei opened.
    function jobStatus(uint256 jobId) external view returns (IERC8183Client.JobStatus) {
        if (_epochJobs[jobId].jobId == 0) revert UnknownJob();
        return kernel.getJob(jobId).status;
    }

    /// @notice The record hash Ronin must submit for a job. Meshuka's verdict hook enforces it.
    function expectedDeliverable(uint256 jobId) external view returns (bytes32) {
        if (_epochJobs[jobId].jobId == 0) revert UnknownJob();
        return _epochJobs[jobId].recordHash;
    }

    /// @notice True when the kernel job carries the epoch-record hash Sensei expected.
    function deliverableMatches(uint256 jobId) external view returns (bool) {
        EpochJob memory epochJob = _epochJobs[jobId];
        if (epochJob.jobId == 0) revert UnknownJob();
        return kernel.getJob(jobId).deliverable == epochJob.recordHash;
    }

    function recordKey(uint256 epoch, uint256 chainId, bytes32 recordHash) public pure returns (bytes32) {
        return keccak256(abi.encode(epoch, chainId, recordHash));
    }

    function _toString(uint256 value) internal pure returns (string memory) {
        if (value == 0) return "0";
        uint256 digits;
        for (uint256 v = value; v != 0; v /= 10) digits++;
        bytes memory buf = new bytes(digits);
        while (value != 0) {
            digits--;
            buf[digits] = bytes1(uint8(48 + (value % 10)));
            value /= 10;
        }
        return string(buf);
    }

    function _toHex(bytes32 value) internal pure returns (string memory) {
        bytes16 symbols = "0123456789abcdef";
        bytes memory buf = new bytes(66);
        buf[0] = "0";
        buf[1] = "x";
        for (uint256 i = 0; i < 32; i++) {
            uint8 b = uint8(value[i]);
            buf[2 + i * 2] = symbols[b >> 4];
            buf[3 + i * 2] = symbols[b & 0x0f];
        }
        return string(buf);
    }
}
