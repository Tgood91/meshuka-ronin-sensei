// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IACPHook} from "../interfaces/IACPHook.sol";
import {IERC8183} from "../interfaces/IERC8183.sol";
import {MockUSDC} from "./MockUSDC.sol";

/// @title MockERC8183
/// @notice Minimal local ERC-8183 kernel so the Meshuka evaluator and verdict
///         hook can be tested. It is not the missing attached ERC-XXXX v2
///         package and it is not a production escrow.
///
/// Hook data encodings follow the public ERC-8183 spec:
///   setProvider  abi.encode(address provider, bytes optParams)
///   setBudget    abi.encode(uint256 amount, bytes optParams)
///   fund         optParams (raw bytes)
///   submit       abi.encode(bytes32 deliverable, bytes optParams)
///   complete     abi.encode(bytes32 reason, bytes optParams)
///   reject       abi.encode(bytes32 reason, bytes optParams)
/// claimRefund is not hookable.
contract MockERC8183 is IERC8183 {
    uint256 public constant REVIEW_GRACE_PERIOD = 24 hours;

    MockUSDC public immutable paymentToken;

    uint256 public jobCounter;
    mapping(uint256 => Job) private _jobs;
    mapping(uint256 => uint256) public submittedAt;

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
    error NotExpired();

    constructor(MockUSDC token) {
        paymentToken = token;
    }

    function getJob(uint256 jobId) external view returns (Job memory) {
        Job memory job = _jobs[jobId];
        if (job.id == 0) revert InvalidJob();
        return job;
    }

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
        string calldata,
        address hook
    ) external returns (uint256 jobId) {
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

    function setProvider(uint256 jobId, address provider, bytes calldata optParams) external {
        Job storage job = _requireJob(jobId);
        if (job.status != JobStatus.Open) revert WrongStatus();
        if (msg.sender != job.client) revert Unauthorized();
        if (job.provider != address(0)) revert WrongStatus();
        if (provider == address(0)) revert ZeroAddress();

        _beforeHook(job.hook, jobId, this.setProvider.selector, abi.encode(provider, optParams));
        job.provider = provider;
        emit ProviderSet(jobId, provider);
        _afterHook(job.hook, jobId, this.setProvider.selector, abi.encode(provider, optParams));
    }

    function setBudget(uint256 jobId, uint256 amount, bytes calldata optParams) external {
        Job storage job = _requireJob(jobId);
        if (job.status != JobStatus.Open) revert WrongStatus();
        if (msg.sender != job.client && msg.sender != job.provider) revert Unauthorized();

        bytes memory data = abi.encode(amount, optParams);
        _beforeHook(job.hook, jobId, this.setBudget.selector, data);
        job.budget = amount;
        emit BudgetSet(jobId, amount);
        _afterHook(job.hook, jobId, this.setBudget.selector, data);
    }

    function fund(uint256 jobId, uint256 expectedBudget, bytes calldata optParams) external {
        Job storage job = _requireJob(jobId);
        if (job.status != JobStatus.Open) revert WrongStatus();
        if (msg.sender != job.client) revert Unauthorized();
        if (job.provider == address(0)) revert ProviderNotSet();
        if (job.budget == 0) revert ZeroBudget();
        if (job.budget != expectedBudget) revert BudgetMismatch();
        if (block.timestamp >= job.expiredAt) revert NotExpired();

        _beforeHook(job.hook, jobId, this.fund.selector, optParams);
        job.status = JobStatus.Funded;
        require(paymentToken.transferFrom(msg.sender, address(this), job.budget), "pull");
        emit JobFunded(jobId, job.budget);
        _afterHook(job.hook, jobId, this.fund.selector, optParams);
    }

    function submit(uint256 jobId, bytes32 deliverable, bytes calldata optParams) external {
        Job storage job = _requireJob(jobId);
        if (job.status != JobStatus.Funded) revert WrongStatus();
        if (msg.sender != job.provider) revert Unauthorized();
        if (block.timestamp >= job.expiredAt) revert NotExpired();

        bytes memory data = abi.encode(deliverable, optParams);
        _beforeHook(job.hook, jobId, this.submit.selector, data);
        job.status = JobStatus.Submitted;
        job.deliverable = deliverable;
        submittedAt[jobId] = block.timestamp;
        emit JobSubmitted(jobId, deliverable);
        _afterHook(job.hook, jobId, this.submit.selector, data);
    }

    function complete(uint256 jobId, bytes32 reason, bytes calldata optParams) external {
        Job storage job = _requireJob(jobId);
        if (job.status != JobStatus.Submitted) revert WrongStatus();
        if (msg.sender != job.evaluator) revert Unauthorized();
        if (block.timestamp >= evaluationDeadline(jobId)) revert NotExpired();

        bytes memory data = abi.encode(reason, optParams);
        _beforeHook(job.hook, jobId, this.complete.selector, data);
        job.status = JobStatus.Completed;
        require(paymentToken.transfer(job.provider, job.budget), "pay");
        emit JobCompleted(jobId, reason);
        _afterHook(job.hook, jobId, this.complete.selector, data);
    }

    function reject(uint256 jobId, bytes32 reason, bytes calldata optParams) external {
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

        bool refund = job.status == JobStatus.Funded || job.status == JobStatus.Submitted;
        job.status = JobStatus.Rejected;
        if (refund) {
            require(paymentToken.transfer(job.client, job.budget), "refund");
        }
        emit JobRejected(jobId, reason, msg.sender);
        _afterHook(job.hook, jobId, this.reject.selector, data);
    }

    function claimRefund(uint256 jobId) external {
        Job storage job = _requireJob(jobId);
        if (job.status != JobStatus.Funded && job.status != JobStatus.Submitted) revert WrongStatus();
        if (block.timestamp < evaluationDeadline(jobId)) revert NotExpired();

        job.status = JobStatus.Expired;
        require(paymentToken.transfer(job.client, job.budget), "refund");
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
}
