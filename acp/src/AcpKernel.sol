// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IACPHook} from "meshuka/interfaces/IACPHook.sol";
import {IERC8183} from "meshuka/interfaces/IERC8183.sol";

interface IERC20Minimal {
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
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
///         - Safe ERC-20 transfer wrapper handling both bool and non-bool returns.
///         - Balance-delta check on fund() to reject fee-on-transfer / rebasing tokens.
///         - Hooks (`IACPHook`) invoked on setProvider, setBudget, fund, submit,
///           complete, and reject; claimRefund is deliberately unhooked so expired
///           escrow refunds can never be blocked.
contract AcpKernel is IERC8183 {
    address public immutable paymentToken;

    uint256 public jobCounter;
    mapping(uint256 => Job) private _jobs;

    uint256 private _locked = 1;

    event JobCreated(
        uint256 indexed jobId,
        address indexed client,
        address provider,
        address evaluator,
        uint256 expiredAt,
        address hook
    );
    event ProviderSet(uint256 indexed jobId, address indexed provider);
    event BudgetSet(uint256 indexed jobId, uint256 amount);
    event JobFunded(uint256 indexed jobId, uint256 budget);
    event JobSubmitted(uint256 indexed jobId, bytes32 deliverable);
    event JobCompleted(uint256 indexed jobId, bytes32 reason);
    event JobRejected(uint256 indexed jobId, bytes32 reason, address indexed rejector);
    event JobExpired(uint256 indexed jobId);

    error ZeroAddress();
    error InvalidJob();
    error WrongStatus();
    error Unauthorized();
    error ExpiryNotFuture();
    error BudgetMismatch();
    error ZeroBudget();
    error ProviderNotSet();
    error JobAlreadyExpired();
    error NotExpired();
    error Reentrancy();
    error TokenTransferFailed();
    error FeeOnTransferNotSupported();

    modifier nonReentrant() {
        if (_locked != 1) revert Reentrancy();
        _locked = 2;
        _;
        _locked = 1;
    }

    constructor(address paymentToken_) {
        if (paymentToken_ == address(0)) revert ZeroAddress();
        paymentToken = paymentToken_;
    }

    function getJob(uint256 jobId) external view returns (Job memory) {
        Job memory job = _jobs[jobId];
        if (job.id == 0) revert InvalidJob();
        return job;
    }

    function createJob(
        address provider,
        address evaluator,
        uint256 expiredAt,
        string calldata,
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
        Job storage job = _requireJob(jobId);
        if (job.status != JobStatus.Open) revert WrongStatus();
        if (msg.sender != job.client) revert Unauthorized();
        if (job.provider == address(0)) revert ProviderNotSet();
        if (job.budget == 0) revert ZeroBudget();
        if (job.budget != expectedBudget) revert BudgetMismatch();
        if (block.timestamp >= job.expiredAt) revert JobAlreadyExpired();

        _beforeHook(job.hook, jobId, this.fund.selector, optParams);

        job.status = JobStatus.Funded;
        uint256 amount = job.budget;

        uint256 balanceBefore = IERC20Minimal(paymentToken).balanceOf(address(this));
        _safeTransferFrom(paymentToken, msg.sender, address(this), amount);
        uint256 balanceAfter = IERC20Minimal(paymentToken).balanceOf(address(this));
        if (balanceAfter - balanceBefore != amount) revert FeeOnTransferNotSupported();

        emit JobFunded(jobId, amount);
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
        emit JobSubmitted(jobId, deliverable);
        _afterHook(job.hook, jobId, this.submit.selector, data);
    }

    function complete(uint256 jobId, bytes32 reason, bytes calldata optParams) external nonReentrant {
        Job storage job = _requireJob(jobId);
        if (job.status != JobStatus.Submitted) revert WrongStatus();
        if (msg.sender != job.evaluator) revert Unauthorized();
        if (block.timestamp >= job.expiredAt) revert JobAlreadyExpired();

        bytes memory data = abi.encode(reason, optParams);
        _beforeHook(job.hook, jobId, this.complete.selector, data);

        job.status = JobStatus.Completed;
        _safeTransfer(paymentToken, job.provider, job.budget);

        emit JobCompleted(jobId, reason);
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
        if (shouldRefund) {
            _safeTransfer(paymentToken, job.client, job.budget);
        }

        emit JobRejected(jobId, reason, msg.sender);
        _afterHook(job.hook, jobId, this.reject.selector, data);
    }

    function claimRefund(uint256 jobId) external nonReentrant {
        Job storage job = _requireJob(jobId);
        if (job.status != JobStatus.Funded && job.status != JobStatus.Submitted) revert WrongStatus();
        if (block.timestamp < job.expiredAt) revert NotExpired();

        job.status = JobStatus.Expired;
        _safeTransfer(paymentToken, job.client, job.budget);
        emit JobExpired(jobId);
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

    function _safeTransfer(address token, address to, uint256 amount) internal {
        (bool ok, bytes memory ret) = token.call(abi.encodeWithSelector(IERC20Minimal.transfer.selector, to, amount));
        if (!ok || (ret.length != 0 && !abi.decode(ret, (bool)))) revert TokenTransferFailed();
    }

    function _safeTransferFrom(address token, address from, address to, uint256 amount) internal {
        (bool ok, bytes memory ret) =
            token.call(abi.encodeWithSelector(IERC20Minimal.transferFrom.selector, from, to, amount));
        if (!ok || (ret.length != 0 && !abi.decode(ret, (bool)))) revert TokenTransferFailed();
    }
}
