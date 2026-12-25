// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IACPHook} from "./interfaces/IACPHook.sol";
import {IERC8183} from "./interfaces/IERC8183.sol";
import {MeshukaEvaluator} from "./MeshukaEvaluator.sol";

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
///         claimRefund is not hookable, so expiry refunds cannot be blocked.
///
///         Local implementation, not the missing attached ERC-XXXX v2 package.
///         Not an ERC-8004 identity contract.
contract MeshukaVerdictHook is IACPHook {
    IERC8183 public immutable kernel;
    MeshukaEvaluator public immutable evaluator;

    bytes4 public immutable completeSelector;
    bytes4 public immutable rejectSelector;

    event VerdictHookChecked(uint256 indexed jobId, bytes4 indexed selector, bool beforeAction);

    error NotKernel();
    error CompletionNotApproved();
    error RejectionNotApproved();

    constructor(IERC8183 kernel_, MeshukaEvaluator evaluator_) {
        kernel = kernel_;
        evaluator = evaluator_;
        completeSelector = IERC8183.complete.selector;
        rejectSelector = IERC8183.reject.selector;
    }

    function beforeAction(uint256 jobId, bytes4 selector, bytes calldata) external view {
        if (msg.sender != address(kernel)) revert NotKernel();

        if (selector == completeSelector) {
            if (!evaluator.completionApproved(jobId)) revert CompletionNotApproved();
            return;
        }

        if (selector == rejectSelector) {
            IERC8183.Job memory job = kernel.getJob(jobId);
            if (job.status == IERC8183.JobStatus.Open) return;
            if (!evaluator.rejectionApproved(jobId)) revert RejectionNotApproved();
        }
    }

    function afterAction(uint256 jobId, bytes4 selector, bytes calldata) external view {
        if (msg.sender != address(kernel)) revert NotKernel();
        jobId;
        selector;
    }
}
