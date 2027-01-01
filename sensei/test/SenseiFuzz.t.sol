// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {SenseiCoordinator} from "../src/SenseiCoordinator.sol";
import {MockERC8183} from "./mocks/MockERC8183.sol";
import {MockUSDC} from "./mocks/MockUSDC.sol";
import {IERC8183} from "./mocks/IERC8183.sol";

abstract contract SenseiFixture is Test {
    address internal constant ADMIN = address(0xAD1);
    address internal constant TREASURY = address(0xC01D);
    address internal constant OPERATOR = address(0x09E8);
    address internal constant RONIN = address(0xA11CE);
    address internal constant MESHUKA = address(0xBEEF);
    uint256 internal constant LIMIT = 100_000_000; // 100 mock USDC

    MockUSDC internal usdc;
    MockERC8183 internal kernel;
    SenseiCoordinator internal sensei;

    function _deploy() internal {
        vm.warp(1_800_000_000);
        usdc = new MockUSDC();
        kernel = new MockERC8183(usdc);
        sensei = _newSensei(LIMIT);
    }

    function _newSensei(uint256 maxBudget) internal returns (SenseiCoordinator) {
        return new SenseiCoordinator(address(kernel), RONIN, MESHUKA, address(0), TREASURY, ADMIN, OPERATOR, maxBudget);
    }
}

contract SenseiFuzzTest is SenseiFixture {
    function setUp() public {
        _deploy();
    }

    function testFuzz_openAcceptsOnlyValidInput(
        uint256 epoch,
        uint256 chainId,
        bytes32 record,
        uint256 expiry,
        uint8 mode
    ) public {
        // Each bit of mode picks a fully random value or one near the valid range.
        if (mode & 1 == 0) epoch = bound(epoch, 0, 8);
        if (mode & 2 == 0) chainId = _supportedChain(chainId);
        if (mode & 4 == 0) expiry = bound(expiry, block.timestamp - 1, block.timestamp + 8 days);

        bytes4 err;
        if (epoch == 0 || epoch > 6) {
            err = SenseiCoordinator.BadEpoch.selector;
        } else if (chainId != 8453 && chainId != 143 && chainId != 56) {
            err = SenseiCoordinator.BadChain.selector;
        } else if (record == 0) {
            err = SenseiCoordinator.EmptyRecord.selector;
        } else if (expiry <= block.timestamp || expiry > block.timestamp + 7 days) {
            err = SenseiCoordinator.BadExpiry.selector;
        }

        vm.prank(OPERATOR);
        if (err != 0) vm.expectRevert(err);
        uint256 id = sensei.openEpochJob(epoch, chainId, record, expiry);
        if (err != 0) return;

        IERC8183.Job memory job = kernel.getJob(id);
        assertEq(sensei.expectedDeliverable(id), record);
        assertEq(job.expiredAt, expiry);
        assertEq(job.provider, RONIN);
        assertEq(job.evaluator, MESHUKA);
    }

    function testFuzz_maxBudgetNeverPassesTheLimit(uint256 value, bool nearLimit) public {
        if (nearLimit) value = bound(value, 0, LIMIT * 2);
        bytes memory err;
        if (value == 0) err = abi.encodeWithSelector(SenseiCoordinator.ZeroBudget.selector);
        else if (value > LIMIT) err = abi.encodeWithSelector(SenseiCoordinator.MaxBudgetTooHigh.selector, value, LIMIT);

        vm.prank(ADMIN);
        if (err.length != 0) vm.expectRevert(err);
        sensei.setMaxBudget(value);
        assertEq(sensei.maxBudget(), err.length == 0 ? value : LIMIT);

        if (err.length != 0) vm.expectRevert(err);
        _newSensei(value);
    }

    function testFuzz_fundMovesExactBudgetAndClearsAllowance(uint256 budget, uint256 cap, uint256 held, bool whole)
        public
    {
        cap = bound(cap, 1, LIMIT);
        budget = bound(budget, 0, cap * 2);
        if (whole) budget -= budget % 5_000; // otherwise almost no run would reach a valid budget
        held = bound(held, 0, cap * 3);
        vm.prank(ADMIN);
        sensei.setMaxBudget(cap);
        usdc.mint(address(sensei), held);
        vm.startPrank(OPERATOR);
        uint256 id = sensei.openEpochJob(1, 8453, "record");

        bool ok = budget != 0 && budget <= cap && budget % 5_000 == 0 && budget <= held;
        if (budget == 0) {
            vm.expectRevert(SenseiCoordinator.ZeroBudget.selector);
        } else if (budget > cap) {
            vm.expectRevert(abi.encodeWithSelector(SenseiCoordinator.ExceedsMaxBudget.selector, budget, cap));
        } else if (budget % 5_000 != 0) {
            vm.expectRevert(abi.encodeWithSelector(SenseiCoordinator.BudgetNotWholeSilver.selector, budget, 5_000));
        } else if (!ok) {
            vm.expectRevert();
        }
        sensei.fundEpochJob(id, budget);

        assertEq(usdc.balanceOf(address(kernel)), ok ? budget : 0);
        assertEq(usdc.balanceOf(address(sensei)), ok ? held - budget : held);
        assertEq(usdc.allowance(address(sensei), address(kernel)), 0);
    }

    function testFuzz_withdrawOnlyReachesTreasury(uint256 held, uint256 amount) public {
        held = bound(held, 0, 1e15);
        amount = bound(amount, 0, 2e15);
        usdc.mint(address(sensei), held);
        bool ok = amount != 0 && amount <= held;

        vm.prank(ADMIN);
        if (!ok) vm.expectRevert();
        sensei.withdrawToTreasury(amount);

        assertEq(usdc.balanceOf(TREASURY), ok ? amount : 0);
        assertEq(usdc.balanceOf(address(sensei)), ok ? held - amount : held);
    }

    function testFuzz_strangersCanDoNothing(address who, uint256 amount) public {
        // This test contract deployed Sensei, so it may bind the hook once.
        vm.assume(who != ADMIN && who != OPERATOR && who != address(this));
        usdc.mint(address(sensei), 1e6);
        vm.prank(OPERATOR);
        uint256 id = sensei.openEpochJob(1, 8453, "record");

        vm.startPrank(who);
        vm.expectRevert(SenseiCoordinator.NotOperator.selector);
        sensei.openEpochJob(2, 8453, "other");
        vm.expectRevert(SenseiCoordinator.NotOperator.selector);
        sensei.fundEpochJob(id, amount);
        vm.expectRevert(SenseiCoordinator.NotOperator.selector);
        sensei.rejectOpenEpochJob(id, "no");
        vm.expectRevert(SenseiCoordinator.NotInitializer.selector);
        sensei.bindJobHook(address(kernel));

        bytes memory notOwner = abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, who);
        vm.expectRevert(notOwner);
        sensei.withdrawToTreasury(amount);
        vm.expectRevert(notOwner);
        sensei.setOperator(who);
        vm.expectRevert(notOwner);
        sensei.setRoninProvider(who);
        vm.expectRevert(notOwner);
        sensei.setMaxBudget(amount);
        vm.expectRevert(notOwner);
        sensei.transferOwnership(who);
    }

    function testFuzz_recordReopensOnlyAfterRejectOrExpiry(uint256 epoch, uint256 chainId, bytes32 record, uint8 end)
        public
    {
        epoch = bound(epoch, 1, 6);
        chainId = _supportedChain(chainId);
        vm.assume(record != 0);
        end = uint8(bound(end, 0, 4)); // 0 open, 1 rejected, 2 funded, 3 completed, 4 expired
        usdc.mint(address(sensei), 1e6);

        vm.startPrank(OPERATOR);
        uint256 id = sensei.openEpochJob(epoch, chainId, record);
        if (end == 1) sensei.rejectOpenEpochJob(id, "no");
        if (end >= 2) sensei.fundEpochJob(id, 1e6);
        vm.stopPrank();
        if (end >= 3) {
            vm.prank(RONIN);
            kernel.submit(id, record, "");
        }
        if (end == 3) {
            vm.prank(MESHUKA);
            kernel.complete(id, "", "");
        }
        if (end == 4) {
            vm.warp(block.timestamp + 3 days);
            kernel.claimRefund(id);
            assertEq(usdc.balanceOf(address(sensei)), 1e6);
        }

        vm.prank(OPERATOR);
        if (end != 1 && end != 4) {
            vm.expectRevert(abi.encodeWithSelector(SenseiCoordinator.DuplicateRecord.selector, id));
        }
        sensei.openEpochJob(epoch, chainId, record);
    }

    function _supportedChain(uint256 seed) internal pure returns (uint256) {
        return [uint256(8453), 143, 56][seed % 3];
    }
}

/// @dev Takes random but allowed actions. An action with no suitable job does nothing.
contract SenseiHandler is SenseiFixture {
    uint256 public minted;
    uint256 public completed;
    uint256 public rejected;
    uint256 public refunded;
    uint256 public swept;
    uint256 private _records;

    constructor(MockUSDC usdc_, MockERC8183 kernel_, SenseiCoordinator sensei_) {
        (usdc, kernel, sensei) = (usdc_, kernel_, sensei_);
    }

    function mint(uint256 amount) external {
        amount = bound(amount, 1, 1e9);
        usdc.mint(address(sensei), amount);
        minted += amount;
    }

    function setMaxBudget(uint256 value) external {
        value = bound(value, 1, LIMIT);
        vm.prank(ADMIN);
        sensei.setMaxBudget(value);
    }

    function openJob(uint256 epoch) external {
        vm.prank(OPERATOR);
        sensei.openEpochJob(1 + epoch % 6, 8453, bytes32(++_records));
    }

    function fund(uint256 seed, uint256 budget) external {
        uint256 id = _find(seed, IERC8183.JobStatus.Open);
        uint256 max = sensei.maxBudget();
        uint256 held = usdc.balanceOf(address(sensei));
        if (held < max) max = held;
        if (id == 0 || max < 5_000 || block.timestamp >= kernel.getJob(id).expiredAt) return;
        budget = bound(budget / 5_000, 1, max / 5_000) * 5_000;
        vm.prank(OPERATOR);
        sensei.fundEpochJob(id, budget);
    }

    function submit(uint256 seed) external {
        uint256 id = _find(seed, IERC8183.JobStatus.Funded);
        if (id == 0 || block.timestamp >= kernel.getJob(id).expiredAt) return;
        vm.prank(RONIN);
        kernel.submit(id, "record", "");
    }

    function complete(uint256 seed) external {
        uint256 id = _find(seed, IERC8183.JobStatus.Submitted);
        if (id == 0 || block.timestamp >= kernel.evaluationDeadline(id)) return;
        vm.prank(MESHUKA);
        kernel.complete(id, "", "");
        completed++;
    }

    function reject(uint256 seed) external {
        uint256 id = _find(seed, IERC8183.JobStatus.Submitted);
        if (id == 0) return;
        vm.prank(MESHUKA);
        kernel.reject(id, "", "");
        rejected++;
    }

    function refund(uint256 seed, bool submitted, uint256 wait) external {
        vm.warp(block.timestamp + wait % 12 hours);
        uint256 id = _find(seed, submitted ? IERC8183.JobStatus.Submitted : IERC8183.JobStatus.Funded);
        if (id == 0 || block.timestamp < kernel.evaluationDeadline(id)) return;
        kernel.claimRefund(id);
        refunded++;
    }

    function withdraw(uint256 amount) external {
        uint256 held = usdc.balanceOf(address(sensei));
        if (held == 0) return;
        amount = bound(amount, 1, held);
        vm.prank(ADMIN);
        sensei.withdrawToTreasury(amount);
        swept++;
    }

    function _find(uint256 seed, IERC8183.JobStatus status) internal view returns (uint256) {
        uint256 count = kernel.jobCounter();
        for (uint256 i; i < count; i++) {
            uint256 id = 1 + (seed % count + i) % count;
            if (kernel.getJob(id).status == status) return id;
        }
        return 0;
    }
}

contract SenseiInvariantTest is SenseiFixture {
    SenseiHandler internal handler;

    function setUp() public {
        _deploy();
        handler = new SenseiHandler(usdc, kernel, sensei);
        targetContract(address(handler));
    }

    /// forge-config: default.invariant.runs = 128
    /// forge-config: default.invariant.depth = 200
    /// forge-config: default.invariant.fail-on-revert = true
    function invariant_everyUsdcIsAccountedFor() public view {
        _checkBooks();
    }

    /// @dev Proves the handler really reaches each outcome, so the invariant cannot pass on idle runs.
    function test_handlerReachesEveryOutcome() public {
        handler.mint(1e9);
        for (uint256 i; i < 4; i++) {
            handler.openJob(i);
            handler.fund(i, 1e6);
        }
        handler.submit(0);
        handler.complete(0);
        handler.submit(1);
        handler.reject(1);
        for (uint256 i; i < 3; i++) {
            handler.refund(2, false, 12 hours - 1);
        }
        handler.withdraw(1e6);
        assertEq(handler.completed(), 1);
        assertEq(handler.rejected(), 1);
        assertGt(handler.refunded(), 0);
        assertEq(handler.swept(), 1);
        _checkBooks();
    }

    function _checkBooks() internal view {
        uint256 live;
        uint256 paid;
        for (uint256 i = 1; i <= kernel.jobCounter(); i++) {
            IERC8183.Job memory job = kernel.getJob(i);
            assertLe(job.budget, LIMIT);
            assertEq(job.budget % 5_000, 0);
            if (job.status == IERC8183.JobStatus.Funded || job.status == IERC8183.JobStatus.Submitted) {
                live += job.budget;
            } else if (job.status == IERC8183.JobStatus.Completed) {
                paid += job.budget;
            }
        }
        assertEq(usdc.balanceOf(address(kernel)), live);
        assertEq(usdc.balanceOf(RONIN), paid);
        assertEq(usdc.balanceOf(address(sensei)) + live + paid + usdc.balanceOf(TREASURY), handler.minted());
        assertEq(usdc.allowance(address(sensei), address(kernel)), 0);
    }
}
