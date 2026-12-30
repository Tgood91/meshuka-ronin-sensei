// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IACPHook} from "./interfaces/IACPHook.sol";
import {IERC8004Identity, IERC8004Reputation} from "./interfaces/IERC8004.sol";
import {IERC8183} from "./interfaces/IERC8183.sol";
import {MeshukaEvaluator} from "./MeshukaEvaluator.sol";

/// @notice A job client that knows which deliverable each of its jobs should carry.
interface IExpectedDeliverable {
    function expectedDeliverable(uint256 jobId) external view returns (bytes32);
}

/// @title MeshukaVerdictHook
/// @notice ERC-8183 verdict hook for the Meshuka evaluator.
///         Implements IACPHook from the public ERC-8183 spec:
///           beforeAction(uint256 jobId, bytes4 selector, bytes data)
///           afterAction(uint256 jobId, bytes4 selector, bytes data)
///         The base-contracts docs call the same interface IERC8183Hook.
///         This hook uses the spec name IACPHook.
///
///         beforeAction can revert and gate complete/reject:
///         - complete is allowed only after MeshukaEvaluator recorded a passing
///           completion verdict for that job.
///         - reject is allowed for the client while the job is Open, and
///           otherwise only after the evaluator recorded a rejection verdict.
///         - submit on a `recordClient` (Sensei) job is allowed only with the exact
///           record hash that client expects. The provider can correct it and retry.
///         claimRefund is not hookable, so expiry refunds cannot be blocked.
///
///         Reputation (ERC-8004): after a submitted job is completed or rejected, the
///         outcome is written to the shared reputation registry for the provider's agent
///         (1 = completed, 0 = rejected, tag1 "acp-job"). A registry failure never blocks
///         payment; anyone can call recordOutcome later to write it.
///
///         Local implementation, not the missing attached ERC-XXXX v2 package.
///         Not an ERC-8004 identity contract.
contract MeshukaVerdictHook is IACPHook {
    IERC8183 public immutable kernel;
    MeshukaEvaluator public immutable evaluator;
    /// @notice Client whose expected deliverable is enforced on submit. Zero turns this off.
    address public immutable recordClient;
    /// @notice Shared ERC-8004 reputation registry. Zero turns reputation off.
    IERC8004Reputation public immutable reputation;

    struct Agent {
        uint256 id;
        bool set;
    }

    /// @notice ERC-8004 agent that receives feedback for a provider address.
    mapping(address => Agent) public agentOf;
    /// @notice True once a job's outcome is in the reputation registry.
    mapping(uint256 => bool) public outcomeRecorded;

    bytes4 public immutable completeSelector;
    bytes4 public immutable rejectSelector;
    bytes4 public constant SUBMIT_SELECTOR = bytes4(keccak256("submit(uint256,bytes32,bytes)"));

    event VerdictHookChecked(uint256 indexed jobId, bytes4 indexed selector, bool beforeAction);

    event AgentSet(address indexed provider, uint256 indexed agentId);
    event OutcomeRecorded(uint256 indexed jobId, uint256 indexed agentId, bool completed, bytes32 verdictHash);
    event OutcomeNotRecorded(uint256 indexed jobId);

    error ZeroAddress();
    error NotKernel();
    error NotEvaluatorOwner();
    error BadReputationRegistry();
    error NotAgentWallet();
    error WrongRecord(bytes32 expected);
    error NothingToRecord();
    error CompletionNotApproved();
    error RejectionNotApproved();

    constructor(
        IERC8183 kernel_,
        MeshukaEvaluator evaluator_,
        address recordClient_,
        IERC8004Reputation reputation_
    ) {
        if (address(kernel_) == address(0) || address(evaluator_) == address(0)) revert ZeroAddress();
        if (address(reputation_) != address(0) && address(reputation_).code.length == 0) {
            revert BadReputationRegistry();
        }
        recordClient = recordClient_;
        reputation = reputation_;
        kernel = kernel_;
        evaluator = evaluator_;
        completeSelector = IERC8183.complete.selector;
        rejectSelector = IERC8183.reject.selector;
    }

    /// @notice Link a provider address to its ERC-8004 agent. Only the evaluator's owner.
    /// @dev The provider must own the agent or be its verified wallet, because feedback
    ///      written to the wrong agent stays in that agent's public history.
    function setAgent(address provider, uint256 agentId) external {
        if (msg.sender != evaluator.owner()) revert NotEvaluatorOwner();
        if (address(reputation) == address(0)) revert BadReputationRegistry();
        IERC8004Identity identity = IERC8004Identity(reputation.getIdentityRegistry());
        if (identity.ownerOf(agentId) != provider && identity.getAgentWallet(agentId) != provider) {
            revert NotAgentWallet();
        }
        agentOf[provider] = Agent(agentId, true);
        emit AgentSet(provider, agentId);
    }

    /// @notice Write a finished job's outcome if the write during settlement did not succeed.
    function recordOutcome(uint256 jobId) external {
        if (!_canRecord(jobId)) revert NothingToRecord();
        if (!_tryRecord(jobId)) revert NothingToRecord();
    }

    function beforeAction(uint256 jobId, bytes4 selector, bytes calldata data) external view {
        if (msg.sender != address(kernel)) revert NotKernel();

        if (selector == completeSelector) {
            if (!evaluator.completionApproved(jobId)) revert CompletionNotApproved();
            return;
        }

        if (selector == rejectSelector) {
            IERC8183.Job memory job = kernel.getJob(jobId);
            if (job.status == IERC8183.JobStatus.Open) return;
            if (!evaluator.rejectionApproved(jobId)) revert RejectionNotApproved();
            return;
        }

        if (selector == SUBMIT_SELECTOR && recordClient != address(0)) {
            if (kernel.getJob(jobId).client != recordClient) return;
            (bytes32 deliverable,) = abi.decode(data, (bytes32, bytes));
            bytes32 expected = IExpectedDeliverable(recordClient).expectedDeliverable(jobId);
            if (deliverable != expected) revert WrongRecord(expected);
        }
    }

    function afterAction(uint256 jobId, bytes4 selector, bytes calldata) external {
        if (msg.sender != address(kernel)) revert NotKernel();
        if (selector != completeSelector && selector != rejectSelector) return;
        if (_canRecord(jobId) && !_tryRecord(jobId)) emit OutcomeNotRecorded(jobId);
    }

    /// @dev Only jobs that use this hook, were submitted, and ended by Meshuka's verdict count.
    ///      A job cancelled before any work was submitted says nothing about the provider.
    function _canRecord(uint256 jobId) internal view returns (bool) {
        if (address(reputation) == address(0) || outcomeRecorded[jobId]) return false;
        IERC8183.Job memory job = kernel.getJob(jobId);
        if (job.hook != address(this) || job.evaluator != address(evaluator)) return false;
        if (job.deliverable == bytes32(0) || !agentOf[job.provider].set) return false;
        return job.status == IERC8183.JobStatus.Completed || job.status == IERC8183.JobStatus.Rejected;
    }

    function _tryRecord(uint256 jobId) internal returns (bool) {
        IERC8183.Job memory job = kernel.getJob(jobId);
        bool completed = job.status == IERC8183.JobStatus.Completed;
        uint256 agentId = agentOf[job.provider].id;

        outcomeRecorded[jobId] = true;
        try reputation.giveFeedback(agentId, completed ? int128(1) : int128(0), 0, "acp-job", "", "", "", bytes32(0)) {
            emit OutcomeRecorded(jobId, agentId, completed, evaluator.jobVerdictHash(jobId));
            return true;
        } catch {
            outcomeRecorded[jobId] = false;
            return false;
        }
    }
}
