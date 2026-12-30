// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IACPHook} from "meshuka/interfaces/IACPHook.sol";
import {IERC8183} from "meshuka/interfaces/IERC8183.sol";

/// @notice The one ERC-3009 call the kernel uses. USDC implements it (FiatToken v2.2),
///         and the bytes signature form also accepts ERC-1271 contract wallets.
interface IERC3009 {
    function receiveWithAuthorization(
        address from,
        address to,
        uint256 value,
        uint256 validAfter,
        uint256 validBefore,
        bytes32 nonce,
        bytes calldata signature
    ) external;
}

/// @title AcpKernel
/// @notice Production ERC-8183 job escrow kernel for the Meshuka / Ronin / Sensei
///         ACP stack on Base Mainnet (8453) and compatible EVM chains.
///
///         Implements the ERC-8183 lifecycle:
///           Open -> Funded -> Submitted -> Completed | Rejected | Expired
///
///         Security properties:
///         - Reentrancy lock across all state-changing lifecycle functions.
///         - Checks-Effects-Interactions (CEI) ordering for all escrow movements.
///         - OpenZeppelin SafeERC20 and ReentrancyGuard.
///         - Balance-delta check on fund() to reject fee-on-transfer / rebasing tokens.
///         - Hooks (`IACPHook`) invoked on setProvider, setBudget, fund, submit,
///           complete, and reject; claimRefund is deliberately unhooked so expired
///           escrow refunds can never be blocked.
///
///         Funding by signature: `fundWithAuthorization` lets a client fund with an
///         ERC-3009 signature instead of an approval, and lets anyone relay it.
contract AcpKernel is IERC8183, ReentrancyGuard {
    using SafeERC20 for IERC20;

    uint256 public constant REVIEW_GRACE_PERIOD = 24 hours;

    address public immutable paymentToken;

    uint256 public jobCounter;
    mapping(uint256 => Job) private _jobs;
    /// @notice Job brief given at creation. Kept out of `Job` so getJob stays cheap for hooks.
    mapping(uint256 => string) public jobDescription;
    /// @notice Timestamp when a job entered Submitted status (used for REVIEW_GRACE_PERIOD).
    mapping(uint256 => uint256) public submittedAt;

    event JobCreated(
        uint256 indexed jobId,
        address indexed client,
        address indexed provider,
        address evaluator,
        uint256 expiredAt,
        address hook
    );
    event ProviderSet(uint256 indexed jobId, address indexed provider);
    event BudgetSet(uint256 indexed jobId, uint256 amount);
    event JobFunded(uint256 indexed jobId, address indexed client, uint256 amount);
    event JobSubmitted(uint256 indexed jobId, address indexed provider, bytes32 deliverable);
    event JobCompleted(uint256 indexed jobId, address indexed evaluator, bytes32 reason);
    event JobRejected(uint256 indexed jobId, address indexed rejector, bytes32 reason);
    event JobExpired(uint256 indexed jobId);
    event PaymentReleased(uint256 indexed jobId, address indexed provider, uint256 amount);
    event Refunded(uint256 indexed jobId, address indexed client, uint256 amount);

    error ZeroAddress();
    error InvalidPaymentToken();
    error InvalidJob();
    error WrongStatus();
    error Unauthorized();
    error ExpiryNotFuture();
    error BudgetMismatch();
    error ZeroBudget();
    error ProviderNotSet();
    error JobAlreadyExpired();
    error NotExpired();
    error FeeOnTransferNotSupported();

    constructor(address paymentToken_) {
        if (paymentToken_ == address(0)) revert ZeroAddress();
        if (paymentToken_.code.length == 0) revert InvalidPaymentToken();
        paymentToken = paymentToken_;
    }

    function getJob(uint256 jobId) external view returns (Job memory) {
        Job memory job = _jobs[jobId];
        if (job.id == 0) revert InvalidJob();
        return job;
    }

    /// @notice Effective deadline for evaluation/refund on a job.
    ///         Submitted jobs get at least REVIEW_GRACE_PERIOD from submission time.
    /// @dev Differs from ERC-8183, which allows claimRefund as soon as expiredAt passes. Here a
    ///      job submitted close to expiredAt can be refunded up to REVIEW_GRACE_PERIOD later.
    function evaluationDeadline(uint256 jobId) public view returns (uint256) {
        Job storage job = _requireJob(jobId);
        if (job.status == JobStatus.Submitted) {
            uint256 reviewEnd = submittedAt[jobId] + REVIEW_GRACE_PERIOD;
            return reviewEnd > job.expiredAt ? reviewEnd : job.expiredAt;
        }
        return job.expiredAt;
    }

    function createJob(
        address provider,
        address evaluator,
        uint256 expiredAt,
        string calldata description,
        address hook
    ) external nonReentrant returns (uint256 jobId) {
        if (evaluator == address(0)) revert ZeroAddress();
        if (expiredAt <= block.timestamp) revert ExpiryNotFuture();

        jobId = ++jobCounter;
        _jobs[jobId] = Job({
            id: jobId,
            client: msg.sender,
            provider: provider,
            evaluator: evaluator,
            hook: hook,
            budget: 0,
            expiredAt: expiredAt,
            status: JobStatus.Open,
            deliverable: bytes32(0)
        });
        jobDescription[jobId] = description;
        emit JobCreated(jobId, msg.sender, provider, evaluator, expiredAt, hook);
    }

    function setProvider(uint256 jobId, address provider, bytes calldata optParams) external nonReentrant {
        Job storage job = _requireJob(jobId);
        if (job.status != JobStatus.Open) revert WrongStatus();
        if (msg.sender != job.client) revert Unauthorized();
        if (job.provider != address(0)) revert WrongStatus();
        if (provider == address(0)) revert ZeroAddress();

        bytes memory data = abi.encode(provider, optParams);
        _beforeHook(job.hook, jobId, this.setProvider.selector, data);
        job.provider = provider;
        emit ProviderSet(jobId, provider);
        _afterHook(job.hook, jobId, this.setProvider.selector, data);
    }

    function setBudget(uint256 jobId, uint256 amount, bytes calldata optParams) external nonReentrant {
        Job storage job = _requireJob(jobId);
        if (job.status != JobStatus.Open) revert WrongStatus();
        if (msg.sender != job.client && msg.sender != job.provider) revert Unauthorized();

        bytes memory data = abi.encode(amount, optParams);
        _beforeHook(job.hook, jobId, this.setBudget.selector, data);
        job.budget = amount;
        emit BudgetSet(jobId, amount);
        _afterHook(job.hook, jobId, this.setBudget.selector, data);
    }

    function fund(uint256 jobId, uint256 expectedBudget, bytes calldata optParams) external nonReentrant {
        Job storage job = _requireFundable(jobId, expectedBudget);
        if (msg.sender != job.client) revert Unauthorized();

        _beforeHook(job.hook, jobId, this.fund.selector, optParams);
        job.status = JobStatus.Funded;

        uint256 balanceBefore = IERC20(paymentToken).balanceOf(address(this));
        IERC20(paymentToken).safeTransferFrom(msg.sender, address(this), expectedBudget);
        _finishFunding(jobId, job, expectedBudget, balanceBefore, optParams);
    }

    /// @notice Fund a job with the client's ERC-3009 `ReceiveWithAuthorization` signature.
    /// @dev Anyone may relay it, so the client needs no gas and no approval. The signed
    ///      `from` is the job client, `to` is this kernel, `value` is the budget, and `nonce`
    ///      must be `authorizationNonce(...)`, which ties the signature to this one job.
    ///      Hooks see this as `fund`.
    function fundWithAuthorization(
        uint256 jobId,
        uint256 expectedBudget,
        bytes calldata optParams,
        uint256 validAfter,
        uint256 validBefore,
        bytes calldata signature
    ) external nonReentrant {
        Job storage job = _requireFundable(jobId, expectedBudget);

        _beforeHook(job.hook, jobId, this.fund.selector, optParams);
        job.status = JobStatus.Funded;

        uint256 balanceBefore = IERC20(paymentToken).balanceOf(address(this));
        IERC3009(paymentToken).receiveWithAuthorization(
            job.client,
            address(this),
            expectedBudget,
            validAfter,
            validBefore,
            authorizationNonce(jobId, expectedBudget, optParams),
            signature
        );
        _finishFunding(jobId, job, expectedBudget, balanceBefore, optParams);
    }

    /// @notice The ERC-3009 nonce a client signs to fund `jobId`. Binding the job, budget and
    ///         hook data here stops a relayer from using the signature for anything else.
    function authorizationNonce(uint256 jobId, uint256 expectedBudget, bytes calldata optParams)
        public
        view
        returns (bytes32)
    {
        return keccak256(abi.encode(block.chainid, address(this), jobId, expectedBudget, keccak256(optParams)));
    }

    function _requireFundable(uint256 jobId, uint256 expectedBudget) internal view returns (Job storage job) {
        job = _requireJob(jobId);
        if (job.status != JobStatus.Open) revert WrongStatus();
        if (job.provider == address(0)) revert ProviderNotSet();
        if (job.budget == 0) revert ZeroBudget();
        if (job.budget != expectedBudget) revert BudgetMismatch();
        if (block.timestamp >= job.expiredAt) revert JobAlreadyExpired();
    }

    function _finishFunding(
        uint256 jobId,
        Job storage job,
        uint256 amount,
        uint256 balanceBefore,
        bytes calldata optParams
    ) internal {
        if (IERC20(paymentToken).balanceOf(address(this)) - balanceBefore != amount) {
            revert FeeOnTransferNotSupported();
        }
        emit JobFunded(jobId, job.client, amount);
        _afterHook(job.hook, jobId, this.fund.selector, optParams);
    }

    function submit(uint256 jobId, bytes32 deliverable, bytes calldata optParams) external nonReentrant {
        Job storage job = _requireJob(jobId);
        if (job.status != JobStatus.Funded) revert WrongStatus();
        if (msg.sender != job.provider) revert Unauthorized();
        if (block.timestamp >= job.expiredAt) revert JobAlreadyExpired();

        bytes memory data = abi.encode(deliverable, optParams);
        _beforeHook(job.hook, jobId, this.submit.selector, data);
        job.status = JobStatus.Submitted;
        job.deliverable = deliverable;
        submittedAt[jobId] = block.timestamp;
        emit JobSubmitted(jobId, msg.sender, deliverable);
        _afterHook(job.hook, jobId, this.submit.selector, data);
    }

    function complete(uint256 jobId, bytes32 reason, bytes calldata optParams) external nonReentrant {
        Job storage job = _requireJob(jobId);
        if (job.status != JobStatus.Submitted) revert WrongStatus();
        if (msg.sender != job.evaluator) revert Unauthorized();
        if (block.timestamp >= evaluationDeadline(jobId)) revert JobAlreadyExpired();

        bytes memory data = abi.encode(reason, optParams);
        _beforeHook(job.hook, jobId, this.complete.selector, data);

        job.status = JobStatus.Completed;
        IERC20(paymentToken).safeTransfer(job.provider, job.budget);

        emit JobCompleted(jobId, msg.sender, reason);
        emit PaymentReleased(jobId, job.provider, job.budget);
        _afterHook(job.hook, jobId, this.complete.selector, data);
    }

    function reject(uint256 jobId, bytes32 reason, bytes calldata optParams) external nonReentrant {
        Job storage job = _requireJob(jobId);
        if (job.status == JobStatus.Open) {
            if (msg.sender != job.client) revert Unauthorized();
        } else if (job.status == JobStatus.Funded || job.status == JobStatus.Submitted) {
            if (msg.sender != job.evaluator) revert Unauthorized();
        } else {
            revert WrongStatus();
        }

        bytes memory data = abi.encode(reason, optParams);
        _beforeHook(job.hook, jobId, this.reject.selector, data);

        bool shouldRefund = job.status == JobStatus.Funded || job.status == JobStatus.Submitted;
        job.status = JobStatus.Rejected;
        emit JobRejected(jobId, msg.sender, reason);
        if (shouldRefund) _refund(jobId, job);
        _afterHook(job.hook, jobId, this.reject.selector, data);
    }

    function claimRefund(uint256 jobId) external nonReentrant {
        Job storage job = _requireJob(jobId);
        if (job.status != JobStatus.Funded && job.status != JobStatus.Submitted) revert WrongStatus();
        if (block.timestamp < evaluationDeadline(jobId)) revert NotExpired();

        job.status = JobStatus.Expired;
        emit JobExpired(jobId);
        _refund(jobId, job);
    }

    function _refund(uint256 jobId, Job storage job) internal {
        IERC20(paymentToken).safeTransfer(job.client, job.budget);
        emit Refunded(jobId, job.client, job.budget);
    }

    function _requireJob(uint256 jobId) internal view returns (Job storage job) {
        job = _jobs[jobId];
        if (job.id == 0) revert InvalidJob();
    }

    function _beforeHook(address hook, uint256 jobId, bytes4 selector, bytes memory data) internal {
        if (hook != address(0)) {
            IACPHook(hook).beforeAction(jobId, selector, data);
        }
    }

    function _afterHook(address hook, uint256 jobId, bytes4 selector, bytes memory data) internal {
        if (hook != address(0)) {
            IACPHook(hook).afterAction(jobId, selector, data);
        }
    }
}
