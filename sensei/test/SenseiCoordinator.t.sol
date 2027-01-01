// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {SenseiCoordinator} from "../src/SenseiCoordinator.sol";
import {IERC8183Client} from "../src/interfaces/IERC8183Client.sol";
import {MockERC8183} from "./mocks/MockERC8183.sol";
import {MockUSDC} from "./mocks/MockUSDC.sol";
import {IERC8183} from "./mocks/IERC8183.sol";
import {IACPHook} from "./mocks/IACPHook.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

contract StubHook is IACPHook {
    function beforeAction(uint256, bytes4, bytes calldata) external {}
    function afterAction(uint256, bytes4, bytes calldata) external {}
}

contract SenseiCoordinatorTest is Test {
    MockUSDC usdc;
    MockERC8183 kernel;
    StubHook stubHook;
    SenseiCoordinator sensei;

    address admin = address(0xAD1);
    address treasury = address(0xC01D); // immutable receive-only cold wallet
    address operator = address(0x09E8);
    address ronin = address(0xA11CE);
    address meshuka = address(0xBEEF);
    address stranger = address(0xBAD);

    bytes32 constant RECORD = keccak256("ronin-epoch-1-base-record");
    uint256 constant BUDGET = 1_000_000; // 1 mock USDC
    uint256 constant MAX_BUDGET = 100_000_000; // 100 mock USDC

    function setUp() public {
        usdc = new MockUSDC();
        kernel = new MockERC8183(usdc);
        stubHook = new StubHook();
        sensei = new SenseiCoordinator(
            address(kernel), ronin, meshuka, address(stubHook), treasury, admin, operator, MAX_BUDGET
        );
    }

    function _openFunded(uint256 epoch, uint256 chainId, bytes32 record) internal returns (uint256 jobId) {
        vm.prank(operator);
        jobId = sensei.openEpochJob(epoch, chainId, record);
        usdc.mint(address(sensei), BUDGET);
        vm.prank(operator);
        sensei.fundEpochJob(jobId, BUDGET);
    }

    function test_rolesStaySeparate() public view {
        assertEq(address(sensei.kernel()), address(kernel));
        assertEq(address(sensei.paymentToken()), address(usdc));
        assertEq(sensei.roninProvider(), ronin);
        assertEq(sensei.meshukaEvaluator(), meshuka);
        assertEq(sensei.jobHook(), address(stubHook));
        assertEq(sensei.treasury(), treasury);
        assertEq(sensei.owner(), admin);
        assertEq(sensei.operator(), operator);
        assertEq(sensei.maxBudget(), MAX_BUDGET);
        assertEq(sensei.SWAPS_ENABLED(), false);
        assertEq(sensei.BROADCAST_ENABLED(), false);
        assertEq(sensei.BASE_SWAP_SIZE_CENTS(), 10);
        assertEq(sensei.EPOCHS_PER_DAY(), 6);
    }

    function test_openEpochJobSetsClientProviderEvaluator() public {
        vm.prank(operator);
        uint256 jobId = sensei.openEpochJob(1, 8453, RECORD);
        IERC8183.Job memory job = kernel.getJob(jobId);

        assertEq(job.client, address(sensei));
        assertEq(job.provider, ronin);
        assertEq(job.evaluator, meshuka);
        assertEq(job.hook, address(stubHook));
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

    function test_openWithExplicitExpiryAndMaxDurationCap() public {
        uint256 expiry = block.timestamp + 2 hours;
        vm.prank(operator);
        uint256 jobId = sensei.openEpochJob(3, 143, RECORD, expiry);
        IERC8183.Job memory job = kernel.getJob(jobId);
        assertEq(job.expiredAt, expiry);
        assertEq(job.hook, address(stubHook));

        uint256 tooLong = block.timestamp + sensei.MAX_JOB_DURATION() + 1;
        vm.prank(operator);
        vm.expectRevert(SenseiCoordinator.BadExpiry.selector);
        sensei.openEpochJob(4, 143, keccak256("too-long"), tooLong);
    }

    function test_bindJobHookIsOneTimeAndLocked() public {
        SenseiCoordinator fresh = new SenseiCoordinator(
            address(kernel), ronin, meshuka, address(0), treasury, admin, operator, MAX_BUDGET
        );
        assertEq(fresh.jobHook(), address(0));
        fresh.bindJobHook(address(stubHook));
        assertEq(fresh.jobHook(), address(stubHook));

        vm.prank(admin);
        vm.expectRevert(SenseiCoordinator.HookAlreadyBound.selector);
        fresh.bindJobHook(address(stubHook));
    }

    function test_acceptsMonadAndBnb() public {
        vm.startPrank(operator);
        uint256 a = sensei.openEpochJob(6, 143, keccak256("monad"));
        uint256 b = sensei.openEpochJob(2, 56, keccak256("bnb"));
        vm.stopPrank();
        assertEq(sensei.getEpochJob(a).chainId, 143);
        assertEq(sensei.getEpochJob(b).chainId, 56);
    }

    function test_fundAndProviderSubmitsEpochRecordClearsAllowance() public {
        uint256 jobId = _openFunded(1, 8453, RECORD);
        IERC8183.Job memory job = kernel.getJob(jobId);
        assertEq(uint256(job.status), uint256(IERC8183.JobStatus.Funded));
        assertEq(job.budget, BUDGET);
        assertEq(usdc.balanceOf(address(kernel)), BUDGET);
        assertEq(usdc.balanceOf(address(sensei)), 0);
        assertEq(usdc.allowance(address(sensei), address(kernel)), 0);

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
        assertEq(uint256(kernel.getJob(jobId).status), uint256(IERC8183.JobStatus.Submitted));
    }

    function test_onlyRoninCanSubmit() public {
        uint256 jobId = _openFunded(1, 8453, RECORD);
        vm.prank(stranger);
        vm.expectRevert(MockERC8183.Unauthorized.selector);
        kernel.submit(jobId, RECORD, "");

        vm.prank(operator);
        vm.expectRevert(MockERC8183.Unauthorized.selector);
        kernel.submit(jobId, RECORD, "");
    }

    function test_senseiCannotCompleteSubmittedJob() public {
        uint256 jobId = _openFunded(1, 8453, RECORD);
        vm.prank(ronin);
        kernel.submit(jobId, RECORD, "");

        vm.prank(address(sensei));
        vm.expectRevert(MockERC8183.Unauthorized.selector);
        kernel.complete(jobId, bytes32(0), "");

        vm.prank(operator);
        vm.expectRevert(MockERC8183.Unauthorized.selector);
        kernel.complete(jobId, bytes32(0), "");

        assertEq(uint256(kernel.getJob(jobId).status), uint256(IERC8183.JobStatus.Submitted));
    }

    function test_senseiHasNoCompleteOrSetKernelFunction() public {
        uint256 jobId = _openFunded(1, 8453, RECORD);
        vm.prank(ronin);
        kernel.submit(jobId, RECORD, "");

        (bool okComplete,) =
            address(sensei).call(abi.encodeWithSignature("complete(uint256,bytes32,bytes)", jobId, bytes32(0), ""));
        assertFalse(okComplete);
        (bool okSetKernel,) = address(sensei).call(abi.encodeWithSignature("setKernel(address)", address(0x1234)));
        assertFalse(okSetKernel);
        assertEq(uint256(kernel.getJob(jobId).status), uint256(IERC8183.JobStatus.Submitted));
    }

    function test_senseiCannotRejectSubmittedJob() public {
        uint256 jobId = _openFunded(1, 8453, RECORD);
        vm.prank(ronin);
        kernel.submit(jobId, RECORD, "");

        vm.prank(operator);
        vm.expectRevert(SenseiCoordinator.NotOpen.selector);
        sensei.rejectOpenEpochJob(jobId, bytes32("no"));

        vm.prank(address(sensei));
        vm.expectRevert(MockERC8183.Unauthorized.selector);
        kernel.reject(jobId, bytes32("no"), "");

        assertEq(uint256(kernel.getJob(jobId).status), uint256(IERC8183.JobStatus.Submitted));
    }

    function test_senseiCannotRejectFundedJob() public {
        uint256 jobId = _openFunded(1, 8453, RECORD);
        vm.prank(operator);
        vm.expectRevert(SenseiCoordinator.NotOpen.selector);
        sensei.rejectOpenEpochJob(jobId, bytes32("no"));

        vm.prank(address(sensei));
        vm.expectRevert(MockERC8183.Unauthorized.selector);
        kernel.reject(jobId, bytes32("no"), "");
    }

    function test_senseiMayRejectOnlyWhileOpen() public {
        vm.prank(operator);
        uint256 jobId = sensei.openEpochJob(1, 8453, RECORD);
        vm.prank(operator);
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

    function test_evaluatorRejectsAndAdminWithdrawsToColdTreasury() public {
        uint256 jobId = _openFunded(1, 8453, RECORD);
        vm.prank(ronin);
        kernel.submit(jobId, keccak256("wrong"), "");

        vm.prank(meshuka);
        kernel.reject(jobId, bytes32("mismatch"), "");
        assertEq(uint256(kernel.getJob(jobId).status), uint256(IERC8183.JobStatus.Rejected));
        assertEq(usdc.balanceOf(address(sensei)), BUDGET);

        vm.prank(operator);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, operator));
        sensei.withdrawToTreasury(BUDGET);

        vm.prank(treasury);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, treasury));
        sensei.withdrawToTreasury(BUDGET);

        vm.prank(admin);
        sensei.withdrawToTreasury(BUDGET);
        assertEq(usdc.balanceOf(treasury), BUDGET);
        assertEq(usdc.balanceOf(address(sensei)), 0);
    }

    function test_rejectsBadEpochChainAndEmptyRecord() public {
        vm.startPrank(operator);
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
        vm.stopPrank();
        assertEq(kernel.jobCounter(), 0);
    }

    function test_constructorRejectsZeroAddressesAndNonContractKernel() public {
        vm.expectRevert(SenseiCoordinator.ZeroAddress.selector);
        new SenseiCoordinator(address(0), ronin, meshuka, address(stubHook), treasury, admin, operator, MAX_BUDGET);

        vm.expectRevert(SenseiCoordinator.InvalidKernel.selector);
        new SenseiCoordinator(address(0x1234), ronin, meshuka, address(stubHook), treasury, admin, operator, MAX_BUDGET);

        vm.expectRevert(SenseiCoordinator.ZeroAddress.selector);
        new SenseiCoordinator(address(kernel), ronin, meshuka, address(stubHook), address(0), admin, operator, MAX_BUDGET);

        vm.expectRevert(SenseiCoordinator.InvalidHook.selector);
        new SenseiCoordinator(address(kernel), ronin, meshuka, address(0xB00C), treasury, admin, operator, MAX_BUDGET);
    }

    function test_retiredProviderCannotBeFunded() public {
        vm.prank(operator);
        uint256 jobId = sensei.openEpochJob(1, 8453, RECORD);

        vm.prank(admin);
        sensei.setRoninProvider(address(0xA11C2));

        usdc.mint(address(sensei), BUDGET);
        vm.prank(operator);
        vm.expectRevert(SenseiCoordinator.RetiredProvider.selector);
        sensei.fundEpochJob(jobId, BUDGET);
    }

    function test_duplicateEpochChainRecordReverts() public {
        vm.startPrank(operator);
        uint256 jobId = sensei.openEpochJob(1, 8453, RECORD);
        vm.expectRevert(abi.encodeWithSelector(SenseiCoordinator.DuplicateRecord.selector, jobId));
        sensei.openEpochJob(1, 8453, RECORD);

        sensei.openEpochJob(1, 8453, keccak256("revised"));
        sensei.openEpochJob(2, 8453, RECORD);
        sensei.openEpochJob(1, 56, RECORD);
        vm.stopPrank();
        assertEq(kernel.jobCounter(), 4);
    }

    function test_roleBoundariesEnforced() public {
        vm.prank(admin);
        vm.expectRevert(SenseiCoordinator.NotOperator.selector);
        sensei.openEpochJob(1, 8453, RECORD);

        bytes memory notAdmin = abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, operator);
        vm.startPrank(operator);
        vm.expectRevert(notAdmin);
        sensei.setOperator(stranger);
        vm.expectRevert(notAdmin);
        sensei.setRoninProvider(stranger);
        vm.expectRevert(notAdmin);
        sensei.setMaxBudget(1);
        vm.expectRevert(notAdmin);
        sensei.withdrawToTreasury(1);
        vm.stopPrank();

        vm.prank(operator);
        uint256 jobId = sensei.openEpochJob(1, 8453, RECORD);
        vm.prank(stranger);
        vm.expectRevert(SenseiCoordinator.NotOperator.selector);
        sensei.fundEpochJob(jobId, BUDGET);
        vm.prank(stranger);
        vm.expectRevert(SenseiCoordinator.NotOperator.selector);
        sensei.rejectOpenEpochJob(jobId, bytes32(0));
    }

    function test_fundEnforcesBudgetBounds() public {
        vm.prank(operator);
        uint256 jobId = sensei.openEpochJob(1, 8453, RECORD);
        vm.prank(operator);
        vm.expectRevert(SenseiCoordinator.ZeroBudget.selector);
        sensei.fundEpochJob(jobId, 0);

        vm.prank(operator);
        vm.expectRevert(abi.encodeWithSelector(SenseiCoordinator.ExceedsMaxBudget.selector, MAX_BUDGET + 1, MAX_BUDGET));
        sensei.fundEpochJob(jobId, MAX_BUDGET + 1);
    }

    function test_fundRefusesBudgetThatIsNotWholeSilver() public {
        usdc.mint(address(sensei), BUDGET * 10);
        vm.startPrank(operator);
        uint256 jobId = sensei.openEpochJob(1, 8453, RECORD);

        uint256[4] memory bad = [uint256(1), 4_999, 5_001, 5_551_234];
        for (uint256 i; i < bad.length; i++) {
            vm.expectRevert(abi.encodeWithSelector(SenseiCoordinator.BudgetNotWholeSilver.selector, bad[i], 5_000));
            sensei.fundEpochJob(jobId, bad[i]);
        }
        assertEq(uint256(kernel.getJob(jobId).status), uint256(IERC8183.JobStatus.Open));
        assertEq(usdc.balanceOf(address(kernel)), 0);

        // The same job can still be funded with the smallest valid budget, 1 Silver.
        sensei.fundEpochJob(jobId, 5_000);
        vm.stopPrank();
        assertEq(uint256(kernel.getJob(jobId).status), uint256(IERC8183.JobStatus.Funded));
        assertEq(usdc.balanceOf(address(kernel)), 5_000);
    }

    function test_unknownJobReverts() public {
        vm.expectRevert(SenseiCoordinator.UnknownJob.selector);
        sensei.getEpochJob(99);
        vm.expectRevert(SenseiCoordinator.UnknownJob.selector);
        sensei.deliverableMatches(99);
    }

    function test_ownershipIsTwoStepAndCannotBeRenounced() public {
        vm.prank(admin);
        sensei.transferOwnership(stranger);
        assertEq(sensei.owner(), admin);
        vm.prank(stranger);
        sensei.acceptOwnership();
        assertEq(sensei.owner(), stranger);
        vm.prank(stranger);
        vm.expectRevert(SenseiCoordinator.RenounceDisabled.selector);
        sensei.renounceOwnership();
    }

    function test_recordCanBeReopenedAfterRejectOrExpiryOnly() public {
        vm.prank(operator);
        uint256 first = sensei.openEpochJob(1, 8453, RECORD);
        vm.prank(operator);
        sensei.rejectOpenEpochJob(first, bytes32("cancel"));

        uint256 second = _openFunded(1, 8453, RECORD);
        assertEq(sensei.jobForRecord(sensei.recordKey(1, 8453, RECORD)), second);
        vm.prank(operator);
        vm.expectRevert(abi.encodeWithSelector(SenseiCoordinator.DuplicateRecord.selector, second));
        sensei.openEpochJob(1, 8453, RECORD);

        vm.warp(block.timestamp + 1 days);
        kernel.claimRefund(second);
        uint256 third = _openFunded(1, 8453, RECORD);
        vm.prank(ronin);
        kernel.submit(third, RECORD, "");
        vm.prank(meshuka);
        kernel.complete(third, bytes32("ok"), "");

        vm.prank(operator);
        vm.expectRevert(abi.encodeWithSelector(SenseiCoordinator.DuplicateRecord.selector, third));
        sensei.openEpochJob(1, 8453, RECORD);
    }

    function test_expectedDeliverable() public {
        vm.prank(operator);
        uint256 jobId = sensei.openEpochJob(1, 8453, RECORD);
        assertEq(sensei.expectedDeliverable(jobId), RECORD);
        vm.expectRevert(SenseiCoordinator.UnknownJob.selector);
        sensei.expectedDeliverable(99);
    }
}
