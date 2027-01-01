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
///         admin sweeps idle or refunded USDC to the immutable cold-wallet
///         `treasury` with `withdrawToTreasury`.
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
    uint256 public constant MAX_JOB_DURATION = 7 days;
    /// @notice Highest per-job budget the owner can ever allow: 100 USDC (6 decimals).
    uint256 public constant MAX_ALLOWED_BUDGET = 100_000_000;
    /// @notice Job budgets must be a multiple of this: 5,000 micro-USDC, the price of 1 Silver.
    uint256 public constant BUDGET_STEP = 5_000;

    bool public constant SWAPS_ENABLED = false;
    bool public constant BROADCAST_ENABLED = false;

    IERC8183Client public immutable kernel;
    IERC20 public immutable paymentToken;
    address public immutable meshukaEvaluator;
    address public immutable treasury;
    address public immutable initializer;

    /// @notice ERC-8183 verdict hook passed to createJob. Locked permanently once set.
    address public jobHook;
    address public operator;
    address public roninProvider;
    uint256 public maxBudget;

    mapping(uint256 => EpochJob) private _epochJobs;
    /// @notice Job id opened for keccak256(epoch, chainId, recordHash), or 0.
    mapping(bytes32 => uint256) public jobForRecord;

    event OperatorSet(address indexed previousOperator, address indexed newOperator);
    event RoninProviderSet(address indexed previousProvider, address indexed newProvider);
    event MaxBudgetSet(uint256 previousMaxBudget, uint256 newMaxBudget);
    event JobHookBound(address indexed hook);
    event TreasuryWithdrawal(address indexed treasury, uint256 amount);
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

    error NotOperator();
    error NotInitializer();
    error ZeroAddress();
    error InvalidKernel();
    error InvalidHook();
    error HookAlreadyBound();
    error BadEpoch();
    error BadChain();
    error BadExpiry();
    error EmptyRecord();
    error ZeroBudget();
    error ExceedsMaxBudget(uint256 budget, uint256 maxBudget);
    error MaxBudgetTooHigh(uint256 requested, uint256 allowed);
    error BudgetNotWholeSilver(uint256 budget, uint256 step);
    error RetiredProvider();
    error DuplicateRecord(uint256 existingJobId);
    error UnknownJob();
    error NotOpen();
    error RenounceDisabled();

    constructor(
        address kernel_,
        address roninProvider_,
        address meshukaEvaluator_,
        address jobHook_,
        address treasury_,
        address admin_,
        address operator_,
        uint256 maxBudget_
    ) Ownable(admin_) {
        if (
            kernel_ == address(0) || roninProvider_ == address(0) || meshukaEvaluator_ == address(0)
                || treasury_ == address(0) || admin_ == address(0) || operator_ == address(0)
        ) {
            revert ZeroAddress();
        }
        if (kernel_.code.length == 0) revert InvalidKernel();
        if (jobHook_ != address(0) && jobHook_.code.length == 0) revert InvalidHook();
        _checkMaxBudget(maxBudget_);

        address token_ = IERC8183Client(kernel_).paymentToken();
        if (token_ == address(0)) revert ZeroAddress();

        kernel = IERC8183Client(kernel_);
        paymentToken = IERC20(token_);
        meshukaEvaluator = meshukaEvaluator_;
        treasury = treasury_;
        initializer = msg.sender;

        if (jobHook_ != address(0)) {
            jobHook = jobHook_;
            emit JobHookBound(jobHook_);
        }
        roninProvider = roninProvider_;
        operator = operator_;
        maxBudget = maxBudget_;

        emit RoninProviderSet(address(0), roninProvider_);
        emit OperatorSet(address(0), operator_);
        emit MaxBudgetSet(0, maxBudget_);
    }

    modifier onlyOperator() {
        if (msg.sender != operator) revert NotOperator();
        _;
    }

    /// @dev Without an owner the coordinator float could never be withdrawn, so renouncing is off.
    function renounceOwnership() public view override onlyOwner {
        revert RenounceDisabled();
    }

    /// @notice One-time binding for DeployAcp to pin MeshukaVerdictHook (which references this coordinator)
    ///         atomically while owner() is already admin. Locked permanently once set.
    function bindJobHook(address hook_) external {
        if (msg.sender != initializer && msg.sender != owner()) revert NotInitializer();
        if (jobHook != address(0)) revert HookAlreadyBound();
        if (hook_ == address(0) || hook_.code.length == 0) revert InvalidHook();
        jobHook = hook_;
        emit JobHookBound(hook_);
    }

    /// @notice Withdraw idle or refunded USDC from the coordinator float to the fixed cold-wallet treasury.
    function withdrawToTreasury(uint256 amount) external onlyOwner {
        if (amount == 0) revert ZeroBudget();
        emit TreasuryWithdrawal(treasury, amount);
        paymentToken.safeTransfer(treasury, amount);
    }

    function setOperator(address newOperator) external onlyOwner {
        if (newOperator == address(0)) revert ZeroAddress();
        emit OperatorSet(operator, newOperator);
        operator = newOperator;
    }

    function setRoninProvider(address newProvider) external onlyOwner {
        if (newProvider == address(0)) revert ZeroAddress();
        emit RoninProviderSet(roninProvider, newProvider);
        roninProvider = newProvider;
    }

    /// @notice Change the per-job cap. It can never go above MAX_ALLOWED_BUDGET.
    function setMaxBudget(uint256 newMaxBudget) external onlyOwner {
        _checkMaxBudget(newMaxBudget);
        emit MaxBudgetSet(maxBudget, newMaxBudget);
        maxBudget = newMaxBudget;
    }

    function _checkMaxBudget(uint256 value) internal pure {
        if (value == 0) revert ZeroBudget();
        if (value > MAX_ALLOWED_BUDGET) revert MaxBudgetTooHigh(value, MAX_ALLOWED_BUDGET);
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
        onlyOperator
        returns (uint256 jobId)
    {
        if (epoch == 0 || epoch > EPOCHS_PER_DAY) revert BadEpoch();
        if (chainId != BASE_CHAIN_ID && chainId != MONAD_CHAIN_ID && chainId != BNB_CHAIN_ID) revert BadChain();
        if (recordHash == bytes32(0)) revert EmptyRecord();
        if (expiredAt <= block.timestamp || expiredAt > block.timestamp + MAX_JOB_DURATION) revert BadExpiry();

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

    /// @notice As the job client, set the budget and fund an Open epoch job from the coordinator float.
    /// @dev Approves exactly `budget` via SafeERC20.forceApprove and clears allowance to 0 in the same tx.
    ///      Meshuka pays whole Silver only, so it could never approve a budget that is not a multiple
    ///      of BUDGET_STEP. Such a budget is refused here, before any USDC moves.
    function fundEpochJob(uint256 jobId, uint256 budget) external onlyOperator {
        EpochJob storage epochJob = _epochJobs[jobId];
        if (epochJob.jobId == 0) revert UnknownJob();
        if (budget == 0) revert ZeroBudget();
        if (budget > maxBudget) revert ExceedsMaxBudget(budget, maxBudget);
        if (budget % BUDGET_STEP != 0) revert BudgetNotWholeSilver(budget, BUDGET_STEP);
        if (epochJob.provider != roninProvider) revert RetiredProvider();

        kernel.setBudget(jobId, budget, "");
        paymentToken.forceApprove(address(kernel), budget);
        kernel.fund(jobId, budget, "");
        paymentToken.forceApprove(address(kernel), 0);
        emit EpochJobFunded(jobId, budget);
    }

    /// @notice As the job client, reject an epoch job that is still Open.
    /// @dev Reverts once the job is Funded or Submitted. After that only the
    ///      evaluator may reject, and only the evaluator may complete.
    function rejectOpenEpochJob(uint256 jobId, bytes32 reason) external onlyOperator {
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
