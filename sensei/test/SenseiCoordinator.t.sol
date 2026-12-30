// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {SenseiCoordinator} from "../src/SenseiCoordinator.sol";
import {IERC8183Client} from "../src/interfaces/IERC8183Client.sol";
import {MockERC8183} from "./mocks/MockERC8183.sol";
import {MockUSDC} from "./mocks/MockUSDC.sol";
import {IERC8183} from "./mocks/IERC8183.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

contract SenseiCoordinatorTest is Test {
    MockUSDC usdc;
    MockERC8183 kernel;
    SenseiCoordinator sensei;

    address owner = address(this);
    address ronin = address(0xA11CE);
    address meshuka = address(0xBEEF);
    address stranger = address(0xBAD);

    bytes32 constant RECORD = keccak256("ronin-epoch-1-base-record");
    uint256 constant BUDGET = 1_000_000; // 1 mock USDC

    function setUp() public {
        usdc = new MockUSDC();
        kernel = new MockERC8183(usdc);
        sensei = new SenseiCoordinator(address(kernel), ronin, meshuka);
        sensei.setPaymentToken(address(usdc));
    }

    function _openFunded(uint256 epoch, uint256 chainId, bytes32 record) internal returns (uint256 jobId) {
        jobId = sensei.openEpochJob(epoch, chainId, record);
        usdc.mint(address(sensei), BUDGET);
        sensei.fundEpochJob(jobId, BUDGET);
    }

    function test_rolesStaySeparate() public view {
        assertEq(address(sensei.kernel()), address(kernel));
        assertEq(sensei.roninProvider(), ronin);
        assertEq(sensei.meshukaEvaluator(), meshuka);
        assertEq(sensei.owner(), owner);
        assertEq(sensei.SWAPS_ENABLED(), false);
        assertEq(sensei.BROADCAST_ENABLED(), false);
        assertEq(sensei.BASE_SWAP_SIZE_CENTS(), 10);
        assertEq(sensei.EPOCHS_PER_DAY(), 6);
    }

    function test_openEpochJobSetsClientProviderEvaluator() public {
        uint256 jobId = sensei.openEpochJob(1, 8453, RECORD);
        IERC8183.Job memory job = kernel.getJob(jobId);

        assertEq(job.client, address(sensei));
        assertEq(job.provider, ronin);
        assertEq(job.evaluator, meshuka);
        assertEq(uint256(job.status), uint256(IERC8183.JobStatus.Open));
        assertEq(job.expiredAt, block.timestamp + sensei.DEFAULT_JOB_DURATION());

        SenseiCoordinator.EpochJob memory stored = sensei.getEpochJob(jobId);
        assertEq(stored.jobId, jobId);
        assertEq(stored.epoch, 1);
        assertEq(stored.chainId, 8453);
        assertEq(stored.recordHash, RECORD);
        assertEq(stored.provider, ronin);
        assertEq(stored.evaluator, meshuka);
        assertEq(sensei.jobForRecord(sensei.recordKey(1, 8453, RECORD)), jobId);
    }

    function test_openWithExplicitExpiryAndHook() public {
        address hook = address(0xB00C);
        sensei.setJobHook(hook);
        uint256 expiry = block.timestamp + 2 hours;
        uint256 jobId = sensei.openEpochJob(3, 143, RECORD, expiry);
        IERC8183.Job memory job = kernel.getJob(jobId);
        assertEq(job.expiredAt, expiry);
        assertEq(job.hook, hook);
        assertEq(job.client, address(sensei));
    }

    function test_acceptsMonadAndBnb() public {
        uint256 a = sensei.openEpochJob(6, 143, keccak256("monad"));
        uint256 b = sensei.openEpochJob(2, 56, keccak256("bnb"));
        assertEq(sensei.getEpochJob(a).chainId, 143);
        assertEq(sensei.getEpochJob(b).chainId, 56);
    }

    function test_fundAndProviderSubmitsEpochRecord() public {
        uint256 jobId = _openFunded(1, 8453, RECORD);
        IERC8183.Job memory job = kernel.getJob(jobId);
        assertEq(uint256(job.status), uint256(IERC8183.JobStatus.Funded));
        assertEq(job.budget, BUDGET);
        assertEq(usdc.balanceOf(address(kernel)), BUDGET);
        assertEq(usdc.balanceOf(address(sensei)), 0);

        vm.prank(ronin);
        kernel.submit(jobId, RECORD, "");

        job = kernel.getJob(jobId);
        assertEq(uint256(job.status), uint256(IERC8183.JobStatus.Submitted));
        assertEq(job.deliverable, RECORD);
        assertTrue(sensei.deliverableMatches(jobId));
        assertEq(uint256(sensei.jobStatus(jobId)), uint256(IERC8183Client.JobStatus.Submitted));
    }

    function test_mismatchedDeliverableIsDetected() public {
        uint256 jobId = _openFunded(1, 8453, RECORD);
        vm.prank(ronin);
        kernel.submit(jobId, keccak256("some-other-record"), "");
        assertFalse(sensei.deliverableMatches(jobId));
        // Sensei still leaves the verdict to Meshuka: the job stays Submitted.
        assertEq(uint256(kernel.getJob(jobId).status), uint256(IERC8183.JobStatus.Submitted));
    }

    function test_onlyRoninCanSubmit() public {
        uint256 jobId = _openFunded(1, 8453, RECORD);
        vm.prank(stranger);
        vm.expectRevert(MockERC8183.Unauthorized.selector);
        kernel.submit(jobId, RECORD, "");

        vm.expectRevert(MockERC8183.Unauthorized.selector);
        kernel.submit(jobId, RECORD, "");
    }

    function test_senseiCannotCompleteSubmittedJob() public {
        uint256 jobId = _openFunded(1, 8453, RECORD);
        vm.prank(ronin);
        kernel.submit(jobId, RECORD, "");

        // Sensei is the client, not the evaluator.
        vm.prank(address(sensei));
        vm.expectRevert(MockERC8183.Unauthorized.selector);
        kernel.complete(jobId, bytes32(0), "");

        // The owner cannot complete through the kernel either.
        vm.expectRevert(MockERC8183.Unauthorized.selector);
        kernel.complete(jobId, bytes32(0), "");

        assertEq(uint256(kernel.getJob(jobId).status), uint256(IERC8183.JobStatus.Submitted));
    }

    function test_senseiHasNoCompleteFunction() public {
        uint256 jobId = _openFunded(1, 8453, RECORD);
        vm.prank(ronin);
        kernel.submit(jobId, RECORD, "");

        (bool okComplete,) = address(sensei).call(abi.encodeWithSignature("complete(uint256,bytes32,bytes)", jobId, bytes32(0), ""));
        assertFalse(okComplete);
        (bool okCompleteEpoch,) = address(sensei).call(abi.encodeWithSignature("completeEpochJob(uint256)", jobId));
        assertFalse(okCompleteEpoch);
        (bool okReject,) = address(sensei).call(abi.encodeWithSignature("reject(uint256,bytes32,bytes)", jobId, bytes32(0), ""));
        assertFalse(okReject);
        assertEq(uint256(kernel.getJob(jobId).status), uint256(IERC8183.JobStatus.Submitted));
    }

    function test_senseiCannotRejectSubmittedJob() public {
        uint256 jobId = _openFunded(1, 8453, RECORD);
        vm.prank(ronin);
        kernel.submit(jobId, RECORD, "");

        vm.expectRevert(SenseiCoordinator.NotOpen.selector);
        sensei.rejectOpenEpochJob(jobId, bytes32("no"));

        vm.prank(address(sensei));
        vm.expectRevert(MockERC8183.Unauthorized.selector);
        kernel.reject(jobId, bytes32("no"), "");

        assertEq(uint256(kernel.getJob(jobId).status), uint256(IERC8183.JobStatus.Submitted));
    }

    function test_senseiCannotRejectFundedJob() public {
        uint256 jobId = _openFunded(1, 8453, RECORD);
        vm.expectRevert(SenseiCoordinator.NotOpen.selector);
        sensei.rejectOpenEpochJob(jobId, bytes32("no"));

        vm.prank(address(sensei));
        vm.expectRevert(MockERC8183.Unauthorized.selector);
        kernel.reject(jobId, bytes32("no"), "");
    }

    function test_senseiMayRejectOnlyWhileOpen() public {
        uint256 jobId = sensei.openEpochJob(1, 8453, RECORD);
        sensei.rejectOpenEpochJob(jobId, bytes32("cancel"));
        assertEq(uint256(kernel.getJob(jobId).status), uint256(IERC8183.JobStatus.Rejected));
    }

    function test_evaluatorCompletesSubmittedJob() public {
        uint256 jobId = _openFunded(1, 8453, RECORD);
        vm.prank(ronin);
        kernel.submit(jobId, RECORD, "");

        vm.prank(meshuka);
        kernel.complete(jobId, bytes32("ok"), "");
        assertEq(uint256(kernel.getJob(jobId).status), uint256(IERC8183.JobStatus.Completed));
        assertEq(usdc.balanceOf(ronin), BUDGET);
    }

    function test_evaluatorRejectsSubmittedJob() public {
        uint256 jobId = _openFunded(1, 8453, RECORD);
        vm.prank(ronin);
        kernel.submit(jobId, keccak256("wrong"), "");

        vm.prank(meshuka);
        kernel.reject(jobId, bytes32("mismatch"), "");
        assertEq(uint256(kernel.getJob(jobId).status), uint256(IERC8183.JobStatus.Rejected));
        assertEq(usdc.balanceOf(address(sensei)), BUDGET);
    }

    function test_rejectsBadEpochChainAndEmptyRecord() public {
        vm.expectRevert(SenseiCoordinator.BadEpoch.selector);
        sensei.openEpochJob(0, 8453, RECORD);
        vm.expectRevert(SenseiCoordinator.BadEpoch.selector);
        sensei.openEpochJob(7, 8453, RECORD);
        vm.expectRevert(SenseiCoordinator.BadChain.selector);
        sensei.openEpochJob(1, 1, RECORD);
        vm.expectRevert(SenseiCoordinator.BadChain.selector);
        sensei.openEpochJob(1, 84532, RECORD);
        vm.expectRevert(SenseiCoordinator.EmptyRecord.selector);
        sensei.openEpochJob(1, 8453, bytes32(0));
        assertEq(kernel.jobCounter(), 0);
    }

    function test_unsetRolesBlockOpening() public {
        SenseiCoordinator noKernel = new SenseiCoordinator(address(0), ronin, meshuka);
        vm.expectRevert(SenseiCoordinator.KernelUnset.selector);
        noKernel.openEpochJob(1, 8453, RECORD);

        SenseiCoordinator noRonin = new SenseiCoordinator(address(kernel), address(0), meshuka);
        vm.expectRevert(SenseiCoordinator.ProviderUnset.selector);
        noRonin.openEpochJob(1, 8453, RECORD);

        SenseiCoordinator noMeshuka = new SenseiCoordinator(address(kernel), ronin, address(0));
        vm.expectRevert(SenseiCoordinator.EvaluatorUnset.selector);
        noMeshuka.openEpochJob(1, 8453, RECORD);
    }

    function test_rolesCanBeSetLater() public {
        SenseiCoordinator blank = new SenseiCoordinator(address(0), address(0), address(0));
        blank.setKernel(address(kernel));
        blank.setRoninProvider(ronin);
        blank.setMeshukaEvaluator(meshuka);
        uint256 jobId = blank.openEpochJob(1, 8453, RECORD);
        IERC8183.Job memory job = kernel.getJob(jobId);
        assertEq(job.client, address(blank));
        assertEq(job.provider, ronin);
        assertEq(job.evaluator, meshuka);

        vm.expectRevert(SenseiCoordinator.ZeroAddress.selector);
        blank.setRoninProvider(address(0));
    }

    function test_duplicateEpochChainRecordReverts() public {
        uint256 jobId = sensei.openEpochJob(1, 8453, RECORD);
        vm.expectRevert(abi.encodeWithSelector(SenseiCoordinator.DuplicateRecord.selector, jobId));
        sensei.openEpochJob(1, 8453, RECORD);

        // A different record, epoch, or chain is a different job.
        sensei.openEpochJob(1, 8453, keccak256("revised"));
        sensei.openEpochJob(2, 8453, RECORD);
        sensei.openEpochJob(1, 56, RECORD);
        assertEq(kernel.jobCounter(), 4);
    }

    function test_onlyOwnerOpensFundsRejectsAndConfigures() public {
        bytes memory notOwner = abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, stranger);
        vm.startPrank(stranger);
        vm.expectRevert(notOwner);
        sensei.openEpochJob(1, 8453, RECORD);
        vm.expectRevert(notOwner);
        sensei.setKernel(address(kernel));
        vm.expectRevert(notOwner);
        sensei.setRoninProvider(ronin);
        vm.expectRevert(notOwner);
        sensei.setMeshukaEvaluator(meshuka);
        vm.expectRevert(notOwner);
        sensei.withdraw(IERC20(address(usdc)), stranger, 0);
        vm.stopPrank();

        uint256 jobId = sensei.openEpochJob(1, 8453, RECORD);
        vm.prank(stranger);
        vm.expectRevert(notOwner);
        sensei.fundEpochJob(jobId, BUDGET);
        vm.prank(stranger);
        vm.expectRevert(notOwner);
        sensei.rejectOpenEpochJob(jobId, bytes32(0));
    }

    function test_fundRequiresPaymentTokenAndBudget() public {
        uint256 jobId = sensei.openEpochJob(1, 8453, RECORD);
        vm.expectRevert(SenseiCoordinator.ZeroBudget.selector);
        sensei.fundEpochJob(jobId, 0);

        SenseiCoordinator noToken = new SenseiCoordinator(address(kernel), ronin, meshuka);
        uint256 other = noToken.openEpochJob(2, 8453, RECORD);
        vm.expectRevert(SenseiCoordinator.PaymentTokenUnset.selector);
        noToken.fundEpochJob(other, BUDGET);
    }

    function test_unknownJobReverts() public {
        vm.expectRevert(SenseiCoordinator.UnknownJob.selector);
        sensei.getEpochJob(99);
        vm.expectRevert(SenseiCoordinator.UnknownJob.selector);
        sensei.deliverableMatches(99);
    }

    function test_ownerWithdrawsRefund() public {
        uint256 jobId = _openFunded(1, 8453, RECORD);
        vm.warp(block.timestamp + 1 days);
        kernel.claimRefund(jobId);
        assertEq(usdc.balanceOf(address(sensei)), BUDGET);

        address treasury = address(0x7EA);
        vm.expectRevert(SenseiCoordinator.ZeroAddress.selector);
        sensei.withdraw(IERC20(address(usdc)), address(0), BUDGET);
        sensei.withdraw(IERC20(address(usdc)), treasury, BUDGET);
        assertEq(usdc.balanceOf(treasury), BUDGET);
    }

    function test_ownershipIsTwoStepAndCannotBeRenounced() public {
        sensei.transferOwnership(stranger);
        assertEq(sensei.owner(), owner);
        vm.prank(stranger);
        sensei.acceptOwnership();
        assertEq(sensei.owner(), stranger);
        vm.prank(stranger);
        vm.expectRevert(SenseiCoordinator.RenounceDisabled.selector);
        sensei.renounceOwnership();
    }

    function test_recordCanBeReopenedAfterRejectOrExpiryOnly() public {
        uint256 first = sensei.openEpochJob(1, 8453, RECORD);
        sensei.rejectOpenEpochJob(first, bytes32("cancel"));

        uint256 second = _openFunded(1, 8453, RECORD);
        assertEq(sensei.jobForRecord(sensei.recordKey(1, 8453, RECORD)), second);
        vm.expectRevert(abi.encodeWithSelector(SenseiCoordinator.DuplicateRecord.selector, second));
        sensei.openEpochJob(1, 8453, RECORD);

        vm.warp(block.timestamp + 1 days);
        kernel.claimRefund(second);
        uint256 third = _openFunded(1, 8453, RECORD);
        vm.prank(ronin);
        kernel.submit(third, RECORD, "");
        vm.prank(meshuka);
        kernel.complete(third, bytes32("ok"), "");

        vm.expectRevert(abi.encodeWithSelector(SenseiCoordinator.DuplicateRecord.selector, third));
        sensei.openEpochJob(1, 8453, RECORD);
    }

    function test_kernelIsFixedAfterFirstJob() public {
        MockERC8183 other = new MockERC8183(usdc);
        sensei.setKernel(address(other));
        sensei.openEpochJob(1, 8453, RECORD);
        vm.expectRevert(SenseiCoordinator.KernelLocked.selector);
        sensei.setKernel(address(kernel));
    }

    function test_expectedDeliverable() public {
        uint256 jobId = sensei.openEpochJob(1, 8453, RECORD);
        assertEq(sensei.expectedDeliverable(jobId), RECORD);
        vm.expectRevert(SenseiCoordinator.UnknownJob.selector);
        sensei.expectedDeliverable(99);
    }
}
