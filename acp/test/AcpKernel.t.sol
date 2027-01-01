// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {AcpKernel} from "../src/AcpKernel.sol";
import {IERC8183} from "meshuka/interfaces/IERC8183.sol";
import {IACPHook} from "meshuka/interfaces/IACPHook.sol";
import {MeshukaEvaluator} from "meshuka/MeshukaEvaluator.sol";
import {MeshukaVerdictHook} from "meshuka/MeshukaVerdictHook.sol";
import {MockUSDC} from "meshuka/mocks/MockUSDC.sol";
import {IERC8004Reputation} from "meshuka/interfaces/IERC8004.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {SenseiCoordinator} from "sensei/SenseiCoordinator.sol";

contract FeeOnTransferToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += (amount - 1);
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract ReentrantHook is IACPHook {
    AcpKernel public immutable target;

    constructor(AcpKernel target_) {
        target = target_;
    }

    function beforeAction(uint256 jobId, bytes4, bytes calldata) external {
        target.claimRefund(jobId);
    }

    function afterAction(uint256, bytes4, bytes calldata) external {}
}

contract AcpIntegrationTest is Test {
    uint256 internal constant SIGNER_PK = 0xA11CE;
    uint256 internal constant MAX_BUDGET = 100_000_000; // 100 USDC

    address internal serverSigner;
    address internal roninProvider = address(0x2001);
    address internal player = address(0x3001);
    address internal treasury = address(0xC01D);
    address internal admin = address(0xAD01);
    address internal operator = address(0x0901);

    MockUSDC internal usdc;
    AcpKernel internal kernel;
    MeshukaEvaluator internal evaluator;
    MeshukaVerdictHook internal hook;
    SenseiCoordinator internal sensei;

    function setUp() public {
        vm.chainId(8453); // Base Mainnet
        vm.warp(1_800_000_000);
        serverSigner = vm.addr(SIGNER_PK);

        usdc = new MockUSDC();
        kernel = new AcpKernel(address(usdc));
        evaluator = new MeshukaEvaluator(kernel, serverSigner, admin);
        sensei = new SenseiCoordinator(
            address(kernel), roninProvider, address(evaluator), address(0), treasury, admin, operator, MAX_BUDGET
        );
        hook = new MeshukaVerdictHook(kernel, evaluator, address(sensei), IERC8004Reputation(address(0)));
        sensei.bindJobHook(address(hook));
        evaluator.bindAllowedClient(address(sensei));

        usdc.mint(address(sensei), 1_000_000_000);
    }

    function _sign(MeshukaEvaluator.Verdict memory v, uint256 pk) internal view returns (bytes memory) {
        bytes32 digest = evaluator.hashVerdict(v);
        (uint8 vv, bytes32 r, bytes32 s) = vm.sign(pk, digest);
        return abi.encodePacked(r, s, vv);
    }

    function test_endToEndBaseMainnetSenseiRoninMeshukaComplete() public {
        bytes32 recordHash = keccak256("epoch-1-base-record");
        uint256 budget = 10_000_000; // 10 USDC = 2,000 Silver * 5,000 micro-USDC
        vm.startPrank(operator);
        uint256 jobId = sensei.openEpochJob(1, 8453, recordHash);
        sensei.fundEpochJob(jobId, budget);
        vm.stopPrank();
        assertEq(usdc.allowance(address(sensei), address(kernel)), 0);

        vm.prank(roninProvider);
        kernel.submit(jobId, recordHash, "");
        assertTrue(sensei.deliverableMatches(jobId));

        MeshukaEvaluator.Verdict memory v = MeshukaEvaluator.Verdict({
            kernel: address(kernel),
            jobId: jobId,
            deliverable: recordHash,
            decision: evaluator.DECISION_COMPLETE(),
            provider: roninProvider,
            player: player,
            silverAmount: 2_000,
            microUsdcPerSilver: 5000,
            microUsdcAmount: budget,
            feeBps: 250,
            channel: evaluator.CHANNEL_STANDARD(),
            settlement: evaluator.SETTLEMENT_IN_GAME(),
            nonce: 1,
            idempotencyKey: keccak256("e2e-complete-1"),
            expiry: block.timestamp + 1 hours,
            chainId: 8453
        });

        uint8 res = evaluator.evaluate(v, _sign(v, SIGNER_PK));
        assertEq(res, evaluator.VERDICT_COMPLETE());
        assertEq(uint8(kernel.getJob(jobId).status), uint8(IERC8183.JobStatus.Completed));
        assertEq(usdc.balanceOf(roninProvider), budget);
        assertEq(usdc.allowance(address(sensei), address(kernel)), 0);
    }

    function test_policyFailureRevertsWithoutRejectingJob() public {
        bytes32 recordHash = keccak256("epoch-policy-check");
        uint256 budget = 50_000;
        vm.startPrank(operator);
        uint256 jobId = sensei.openEpochJob(1, 8453, recordHash);
        sensei.fundEpochJob(jobId, budget);
        vm.stopPrank();

        vm.prank(roninProvider);
        kernel.submit(jobId, recordHash, "");

        MeshukaEvaluator.Verdict memory badVerdict = MeshukaEvaluator.Verdict({
            kernel: address(kernel),
            jobId: jobId,
            deliverable: recordHash,
            decision: evaluator.DECISION_COMPLETE(),
            provider: roninProvider,
            player: player,
            silverAmount: 10,
            microUsdcPerSilver: 1000, // peg drift
            microUsdcAmount: 10_000,
            feeBps: 250,
            channel: evaluator.CHANNEL_STANDARD(),
            settlement: evaluator.SETTLEMENT_IN_GAME(),
            nonce: 99,
            idempotencyKey: keccak256("e2e-policy-drift"),
            expiry: block.timestamp + 1 hours,
            chainId: 8453
        });

        bytes memory badSig = _sign(badVerdict, SIGNER_PK);
        vm.expectRevert(MeshukaEvaluator.PolicyViolation.selector);
        evaluator.evaluate(badVerdict, badSig);
        assertEq(uint8(kernel.getJob(jobId).status), uint8(IERC8183.JobStatus.Submitted));
        assertFalse(evaluator.nonceUsed(99));
    }

    function test_endToEndBaseMainnetSignedRejectRefundsSenseiAndAdminWithdrawsToTreasury() public {
        bytes32 liveRecord = keccak256("epoch-live-escrow");
        bytes32 rejectedRecord = keccak256("epoch-2-base-record");
        uint256 liveBudget = 5_000_000; // 5 USDC stays isolated in AcpKernel
        uint256 rejectBudget = 10_000_000; // 10 USDC gets rejected & refunded to Sensei

        uint256 senseiBefore = usdc.balanceOf(address(sensei));
        vm.startPrank(operator);
        uint256 liveJobId = sensei.openEpochJob(1, 8453, liveRecord);
        sensei.fundEpochJob(liveJobId, liveBudget);
        uint256 rejectedJobId = sensei.openEpochJob(2, 8453, rejectedRecord);
        sensei.fundEpochJob(rejectedJobId, rejectBudget);
        vm.stopPrank();

        vm.prank(roninProvider);
        kernel.submit(rejectedJobId, rejectedRecord, "");

        MeshukaEvaluator.Verdict memory v = MeshukaEvaluator.Verdict({
            kernel: address(kernel),
            jobId: rejectedJobId,
            deliverable: rejectedRecord,
            decision: evaluator.DECISION_REJECT(),
            provider: roninProvider,
            player: player,
            silverAmount: 2_000,
            microUsdcPerSilver: 5000,
            microUsdcAmount: rejectBudget,
            feeBps: 250,
            channel: evaluator.CHANNEL_STANDARD(),
            settlement: evaluator.SETTLEMENT_IN_GAME(),
            nonce: 2,
            idempotencyKey: keccak256("e2e-reject-2"),
            expiry: block.timestamp + 1 hours,
            chainId: 8453
        });

        uint8 res = evaluator.evaluate(v, _sign(v, SIGNER_PK));
        assertEq(res, evaluator.VERDICT_REJECT());
        assertEq(uint8(kernel.getJob(rejectedJobId).status), uint8(IERC8183.JobStatus.Rejected));
        assertEq(usdc.balanceOf(address(kernel)), liveBudget);
        assertEq(usdc.balanceOf(address(sensei)), senseiBefore - liveBudget);

        // Non-admin (including operator & treasury) cannot withdraw
        vm.prank(operator);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, operator));
        sensei.withdrawToTreasury(rejectBudget);

        vm.prank(treasury);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, treasury));
        sensei.withdrawToTreasury(rejectBudget);

        // Admin sweeps refunded USDC to immutable cold-wallet treasury; live escrow stays intact
        vm.prank(admin);
        sensei.withdrawToTreasury(rejectBudget);
        assertEq(usdc.balanceOf(treasury), rejectBudget);
        assertEq(usdc.balanceOf(address(kernel)), liveBudget);
    }

    function test_submittedJobGets24hReviewGracePeriodBeforeClaimRefund() public {
        bytes32 recordHash = keccak256("epoch-grace-period");
        uint256 budget = 50_000;
        vm.startPrank(operator);
        uint256 jobId = sensei.openEpochJob(3, 8453, recordHash);
        sensei.fundEpochJob(jobId, budget);
        vm.stopPrank();

        uint256 expiredAt = kernel.getJob(jobId).expiredAt;
        // Provider submits 10 seconds before expiredAt
        vm.warp(expiredAt - 10);
        vm.prank(roninProvider);
        kernel.submit(jobId, recordHash, "");

        uint256 deadline = kernel.evaluationDeadline(jobId);
        assertEq(deadline, (expiredAt - 10) + kernel.REVIEW_GRACE_PERIOD());

        // Cannot claimRefund at original expiredAt while inside the 24h review grace window
        vm.warp(expiredAt);
        vm.expectRevert(AcpKernel.NotExpired.selector);
        kernel.claimRefund(jobId);

        // Evaluator can still complete during the grace window, or refund succeeds after deadline
        vm.warp(deadline);
        address stranger = address(0x9999);
        vm.prank(stranger);
        kernel.claimRefund(jobId);
        assertEq(uint8(kernel.getJob(jobId).status), uint8(IERC8183.JobStatus.Expired));
        assertEq(usdc.balanceOf(address(sensei)), 1_000_000_000);
    }

    function test_foreignJobBlockedByAllowedClient() public {
        address foreignClient = address(0xF001);
        usdc.mint(foreignClient, 50_000);
        vm.startPrank(foreignClient);
        uint256 jobId = kernel.createJob(roninProvider, address(evaluator), block.timestamp + 1 days, "foreign", address(0));
        kernel.setBudget(jobId, 50_000, "");
        usdc.approve(address(kernel), 50_000);
        kernel.fund(jobId, 50_000, "");
        vm.stopPrank();

        bytes32 deliverable = keccak256("foreign-deliverable");
        vm.prank(roninProvider);
        kernel.submit(jobId, deliverable, "");

        MeshukaEvaluator.Verdict memory v = MeshukaEvaluator.Verdict({
            kernel: address(kernel),
            jobId: jobId,
            deliverable: deliverable,
            decision: evaluator.DECISION_COMPLETE(),
            provider: roninProvider,
            player: player,
            silverAmount: 10,
            microUsdcPerSilver: 5000,
            microUsdcAmount: 50_000,
            feeBps: 0,
            channel: evaluator.CHANNEL_STANDARD(),
            settlement: evaluator.SETTLEMENT_IN_GAME(),
            nonce: 777,
            idempotencyKey: keccak256("foreign-job"),
            expiry: block.timestamp + 1 hours,
            chainId: 8453
        });

        bytes memory sig = _sign(v, SIGNER_PK);
        vm.expectRevert(MeshukaEvaluator.UnauthorizedClient.selector);
        evaluator.evaluate(v, sig);
    }

    function test_feeOnTransferTokenIsRejected() public {
        FeeOnTransferToken fot = new FeeOnTransferToken();
        AcpKernel fotKernel = new AcpKernel(address(fot));
        fot.mint(address(this), 1_000);
        uint256 jobId =
            fotKernel.createJob(roninProvider, address(evaluator), block.timestamp + 1 days, "fot", address(0));
        fotKernel.setBudget(jobId, 100, "");
        fot.approve(address(fotKernel), 100);
        vm.expectRevert(AcpKernel.FeeOnTransferNotSupported.selector);
        fotKernel.fund(jobId, 100, "");
    }

    function test_reentrantHookIsBlocked() public {
        ReentrantHook badHook = new ReentrantHook(kernel);
        uint256 jobId =
            kernel.createJob(roninProvider, address(evaluator), block.timestamp + 1 days, "reent", address(badHook));
        vm.expectRevert(ReentrancyGuard.ReentrancyGuardReentrantCall.selector);
        kernel.setBudget(jobId, 100, "");
    }

    function test_zeroOrEoaPaymentTokenReverts() public {
        vm.expectRevert(AcpKernel.ZeroAddress.selector);
        new AcpKernel(address(0));

        vm.expectRevert(AcpKernel.InvalidPaymentToken.selector);
        new AcpKernel(address(0xDEAD));
    }

    function testFuzz_escrowRoundTripCompleteOrRefund(uint256 silver, bool shouldComplete) public {
        silver = bound(silver, 1, 20_000);
        uint256 budget = silver * 5000;
        bytes32 recordHash = keccak256(abi.encode(silver, shouldComplete));
        uint256 epoch = (silver % 6) + 1;

        uint256 senseiBefore = usdc.balanceOf(address(sensei));
        uint256 roninBefore = usdc.balanceOf(roninProvider);
        vm.startPrank(operator);
        uint256 jobId = sensei.openEpochJob(epoch, 8453, recordHash);
        sensei.fundEpochJob(jobId, budget);
        vm.stopPrank();

        vm.prank(roninProvider);
        kernel.submit(jobId, recordHash, "");

        MeshukaEvaluator.Verdict memory v = MeshukaEvaluator.Verdict({
            kernel: address(kernel),
            jobId: jobId,
            deliverable: recordHash,
            decision: shouldComplete ? evaluator.DECISION_COMPLETE() : evaluator.DECISION_REJECT(),
            provider: roninProvider,
            player: player,
            silverAmount: silver,
            microUsdcPerSilver: 5000,
            microUsdcAmount: budget,
            feeBps: 500,
            channel: evaluator.CHANNEL_STANDARD(),
            settlement: evaluator.SETTLEMENT_IN_GAME(),
            nonce: silver,
            idempotencyKey: keccak256(abi.encode("fuzz", silver, shouldComplete)),
            expiry: block.timestamp + 1 hours,
            chainId: 8453
        });

        evaluator.evaluate(v, _sign(v, SIGNER_PK));
        assertEq(usdc.allowance(address(sensei), address(kernel)), 0);
        if (shouldComplete) {
            assertEq(usdc.balanceOf(roninProvider), roninBefore + budget);
            assertEq(usdc.balanceOf(address(sensei)), senseiBefore - budget);
        } else {
            assertEq(usdc.balanceOf(roninProvider), roninBefore);
            assertEq(usdc.balanceOf(address(sensei)), senseiBefore);
        }
    }

    function testFuzz_claimRefundAfterExpiryAlwaysReturnsEscrow(uint256 budget, uint256 extraDelay) public {
        budget = bound(budget, 1, MAX_BUDGET / 5_000) * 5_000; // Sensei funds whole Silver only
        extraDelay = bound(extraDelay, 0, 365 days);

        bytes32 recordHash = keccak256(abi.encode("expire", budget, extraDelay));
        uint256 senseiBefore = usdc.balanceOf(address(sensei));
        vm.startPrank(operator);
        uint256 jobId = sensei.openEpochJob(1, 8453, recordHash);
        sensei.fundEpochJob(jobId, budget);
        vm.stopPrank();

        uint256 expiredAt = kernel.getJob(jobId).expiredAt;
        vm.warp(expiredAt + extraDelay);
        kernel.claimRefund(jobId);

        assertEq(uint8(kernel.getJob(jobId).status), uint8(IERC8183.JobStatus.Expired));
        assertEq(usdc.balanceOf(address(sensei)), senseiBefore);
    }
}
