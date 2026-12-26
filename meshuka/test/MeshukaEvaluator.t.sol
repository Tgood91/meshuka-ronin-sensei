// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {MockUSDC} from "../src/mocks/MockUSDC.sol";
import {MockERC8183} from "../src/mocks/MockERC8183.sol";
import {MeshukaEvaluator} from "../src/MeshukaEvaluator.sol";
import {MeshukaVerdictHook} from "../src/MeshukaVerdictHook.sol";
import {IERC8183} from "../src/interfaces/IERC8183.sol";
import {IACPHook} from "../src/interfaces/IACPHook.sol";

contract MeshukaEvaluatorTest is Test {
    uint256 internal constant SIGNER_PK = 0xA11CE;
    uint256 internal constant OTHER_PK = 0xB0B;

    MockUSDC internal token;
    MockERC8183 internal kernel;
    MeshukaEvaluator internal evaluator;
    MeshukaVerdictHook internal hook;

    address internal signer;
    address internal client = address(0xC1);
    address internal provider = address(0xB2);
    address internal player = address(0xD3);

    function setUp() public {
        vm.chainId(84532);
        signer = vm.addr(SIGNER_PK);

        token = new MockUSDC();
        kernel = new MockERC8183(token);
        evaluator = new MeshukaEvaluator(IERC8183(address(kernel)), signer);
        hook = new MeshukaVerdictHook(IERC8183(address(kernel)), evaluator);

        token.mint(client, 1_000_000_000);
        vm.prank(client);
        token.approve(address(kernel), type(uint256).max);
    }

    function _submittedJob() internal returns (uint256 jobId, bytes32 deliverable) {
        vm.prank(client);
        jobId = kernel.createJob(provider, address(evaluator), block.timestamp + 7 days, "meshuka", address(hook));
        vm.prank(client);
        kernel.setBudget(jobId, 5_000, "");
        vm.prank(client);
        kernel.fund(jobId, 5_000, "");
        deliverable = keccak256(abi.encode("deliverable", jobId));
        vm.prank(provider);
        kernel.submit(jobId, deliverable, "");
    }

    function _baseVerdict(uint256 jobId, bytes32 deliverable) internal view returns (MeshukaEvaluator.Verdict memory v) {
        v.kernel = address(kernel);
        v.jobId = jobId;
        v.deliverable = deliverable;
        v.decision = evaluator.DECISION_COMPLETE();
        v.player = player;
        v.silverAmount = 100;
        v.microUsdcPerSilver = 5000;
        v.microUsdcAmount = 100 * 5000;
        v.feeBps = 500;
        v.channel = evaluator.CHANNEL_STANDARD();
        v.settlement = evaluator.SETTLEMENT_IN_GAME();
        v.nonce = 1;
        v.idempotencyKey = keccak256("idem-1");
        v.expiry = block.timestamp + 1 hours;
        v.chainId = block.chainid;
    }

    function _sign(MeshukaEvaluator.Verdict memory v, uint256 pk) internal view returns (bytes memory) {
        bytes32 digest = evaluator.hashVerdict(v);
        (uint8 vv, bytes32 r, bytes32 s) = vm.sign(pk, digest);
        return abi.encodePacked(r, s, vv);
    }

    function _status(uint256 jobId) internal view returns (IERC8183.JobStatus) {
        return kernel.getJob(jobId).status;
    }

    function test_hookImplementsSpecInterface() public view {
        assertEq(hook.completeSelector(), IERC8183.complete.selector);
        assertEq(hook.rejectSelector(), IERC8183.reject.selector);
        IACPHook(address(hook));
    }

    function test_completeOnValidServerSignedVerdict() public {
        (uint256 jobId, bytes32 deliverable) = _submittedJob();
        MeshukaEvaluator.Verdict memory v = _baseVerdict(jobId, deliverable);
        uint8 verdict = evaluator.evaluate(v, _sign(v, SIGNER_PK));
        assertEq(verdict, evaluator.VERDICT_COMPLETE());
        assertEq(uint8(_status(jobId)), uint8(IERC8183.JobStatus.Completed));
        assertEq(token.balanceOf(provider), 5_000);
        assertTrue(evaluator.completionApproved(jobId));
    }

    function test_signedRejectRejectsJob() public {
        (uint256 jobId, bytes32 deliverable) = _submittedJob();
        MeshukaEvaluator.Verdict memory v = _baseVerdict(jobId, deliverable);
        v.decision = evaluator.DECISION_REJECT();
        uint8 verdict = evaluator.evaluate(v, _sign(v, SIGNER_PK));
        assertEq(verdict, evaluator.VERDICT_REJECT());
        assertEq(uint8(_status(jobId)), uint8(IERC8183.JobStatus.Rejected));
        assertEq(token.balanceOf(client), 1_000_000_000);
    }

    function test_clientSignatureCannotAuthorizeVerdict() public {
        (uint256 jobId, bytes32 deliverable) = _submittedJob();
        MeshukaEvaluator.Verdict memory v = _baseVerdict(jobId, deliverable);
        bytes memory badSig = _sign(v, OTHER_PK);
        vm.expectRevert(MeshukaEvaluator.BadSignature.selector);
        evaluator.evaluate(v, badSig);
        assertEq(uint8(_status(jobId)), uint8(IERC8183.JobStatus.Submitted));
    }

    function test_replayedNonceReverts() public {
        (uint256 jobId, bytes32 deliverable) = _submittedJob();
        MeshukaEvaluator.Verdict memory v = _baseVerdict(jobId, deliverable);
        evaluator.evaluate(v, _sign(v, SIGNER_PK));

        (uint256 jobId2, bytes32 deliverable2) = _submittedJob();
        MeshukaEvaluator.Verdict memory v2 = _baseVerdict(jobId2, deliverable2);
        v2.nonce = v.nonce;
        v2.idempotencyKey = keccak256("idem-2");
        bytes memory replaySig = _sign(v2, SIGNER_PK);
        vm.expectRevert(MeshukaEvaluator.Replay.selector);
        evaluator.evaluate(v2, replaySig);
        assertEq(uint8(_status(jobId2)), uint8(IERC8183.JobStatus.Submitted));
    }

    function test_replayedIdempotencyKeyReverts() public {
        (uint256 jobId, bytes32 deliverable) = _submittedJob();
        MeshukaEvaluator.Verdict memory v = _baseVerdict(jobId, deliverable);
        evaluator.evaluate(v, _sign(v, SIGNER_PK));

        (uint256 jobId2, bytes32 deliverable2) = _submittedJob();
        MeshukaEvaluator.Verdict memory v2 = _baseVerdict(jobId2, deliverable2);
        v2.nonce = 2;
        v2.idempotencyKey = v.idempotencyKey;
        bytes memory replaySig = _sign(v2, SIGNER_PK);
        vm.expectRevert(MeshukaEvaluator.Replay.selector);
        evaluator.evaluate(v2, replaySig);
    }

    function test_goldenCasesPegDriftIsRejected() public {
        (uint256 jobId, bytes32 deliverable) = _submittedJob();
        MeshukaEvaluator.Verdict memory v = _baseVerdict(jobId, deliverable);
        v.microUsdcPerSilver = 1000;
        v.microUsdcAmount = v.silverAmount * 1000;
        uint8 verdict = evaluator.evaluate(v, _sign(v, SIGNER_PK));
        assertEq(verdict, evaluator.VERDICT_REJECT());
        assertEq(uint8(_status(jobId)), uint8(IERC8183.JobStatus.Rejected));
    }

    function test_microUsdcMismatchIsRejected() public {
        (uint256 jobId, bytes32 deliverable) = _submittedJob();
        MeshukaEvaluator.Verdict memory v = _baseVerdict(jobId, deliverable);
        v.microUsdcAmount = v.silverAmount * 5000 + 1;
        uint8 verdict = evaluator.evaluate(v, _sign(v, SIGNER_PK));
        assertEq(verdict, evaluator.VERDICT_REJECT());
        assertEq(uint8(_status(jobId)), uint8(IERC8183.JobStatus.Rejected));
    }

    function test_feeAbove500BpsIsRejected() public {
        (uint256 jobId, bytes32 deliverable) = _submittedJob();
        MeshukaEvaluator.Verdict memory v = _baseVerdict(jobId, deliverable);
        v.feeBps = 501;
        uint8 verdict = evaluator.evaluate(v, _sign(v, SIGNER_PK));
        assertEq(verdict, evaluator.VERDICT_REJECT());
        assertEq(uint8(_status(jobId)), uint8(IERC8183.JobStatus.Rejected));
    }

    function test_feeAt500BpsCompletes() public {
        (uint256 jobId, bytes32 deliverable) = _submittedJob();
        MeshukaEvaluator.Verdict memory v = _baseVerdict(jobId, deliverable);
        v.feeBps = 500;
        uint8 verdict = evaluator.evaluate(v, _sign(v, SIGNER_PK));
        assertEq(verdict, evaluator.VERDICT_COMPLETE());
    }

    function test_brokerRealWorldSettlementIsRejected() public {
        (uint256 jobId, bytes32 deliverable) = _submittedJob();
        MeshukaEvaluator.Verdict memory v = _baseVerdict(jobId, deliverable);
        v.channel = evaluator.CHANNEL_BROKER();
        v.settlement = evaluator.SETTLEMENT_REAL_WORLD();
        uint8 verdict = evaluator.evaluate(v, _sign(v, SIGNER_PK));
        assertEq(verdict, evaluator.VERDICT_REJECT());
        assertEq(uint8(_status(jobId)), uint8(IERC8183.JobStatus.Rejected));
        assertEq(evaluator.dailyCashedOut(player, block.timestamp), 0);
    }

    function test_brokerInGameCashCompletes() public {
        (uint256 jobId, bytes32 deliverable) = _submittedJob();
        MeshukaEvaluator.Verdict memory v = _baseVerdict(jobId, deliverable);
        v.channel = evaluator.CHANNEL_BROKER();
        v.settlement = evaluator.SETTLEMENT_IN_GAME();
        uint8 verdict = evaluator.evaluate(v, _sign(v, SIGNER_PK));
        assertEq(verdict, evaluator.VERDICT_COMPLETE());
    }

    function test_dailyCashOutCap() public {
        (uint256 jobId, bytes32 deliverable) = _submittedJob();
        MeshukaEvaluator.Verdict memory v = _baseVerdict(jobId, deliverable);
        v.settlement = evaluator.SETTLEMENT_REAL_WORLD();
        v.silverAmount = 20_000;
        v.microUsdcAmount = 20_000 * 5000;
        uint8 verdict = evaluator.evaluate(v, _sign(v, SIGNER_PK));
        assertEq(verdict, evaluator.VERDICT_COMPLETE());
        assertEq(evaluator.dailyCashedOut(player, block.timestamp), 20_000);

        (uint256 jobId2, bytes32 deliverable2) = _submittedJob();
        MeshukaEvaluator.Verdict memory v2 = _baseVerdict(jobId2, deliverable2);
        v2.settlement = evaluator.SETTLEMENT_REAL_WORLD();
        v2.silverAmount = 1;
        v2.microUsdcAmount = 5000;
        v2.nonce = 2;
        v2.idempotencyKey = keccak256("idem-2");
        uint8 verdict2 = evaluator.evaluate(v2, _sign(v2, SIGNER_PK));
        assertEq(verdict2, evaluator.VERDICT_REJECT());
        assertEq(uint8(_status(jobId2)), uint8(IERC8183.JobStatus.Rejected));
        assertEq(evaluator.dailyCashedOut(player, block.timestamp), 20_000);
    }

    function test_dailyCashOutResetsNextDay() public {
        (uint256 jobId, bytes32 deliverable) = _submittedJob();
        MeshukaEvaluator.Verdict memory v = _baseVerdict(jobId, deliverable);
        v.settlement = evaluator.SETTLEMENT_REAL_WORLD();
        v.silverAmount = 20_000;
        v.microUsdcAmount = 20_000 * 5000;
        evaluator.evaluate(v, _sign(v, SIGNER_PK));

        vm.warp(block.timestamp + 1 days);
        (uint256 jobId2, bytes32 deliverable2) = _submittedJob();
        MeshukaEvaluator.Verdict memory v2 = _baseVerdict(jobId2, deliverable2);
        v2.settlement = evaluator.SETTLEMENT_REAL_WORLD();
        v2.silverAmount = 20_000;
        v2.microUsdcAmount = 20_000 * 5000;
        v2.nonce = 2;
        v2.idempotencyKey = keccak256("idem-next-day");
        v2.expiry = block.timestamp + 1 hours;
        uint8 verdict2 = evaluator.evaluate(v2, _sign(v2, SIGNER_PK));
        assertEq(verdict2, evaluator.VERDICT_COMPLETE());
    }

    function test_expiredVerdictReverts() public {
        (uint256 jobId, bytes32 deliverable) = _submittedJob();
        MeshukaEvaluator.Verdict memory v = _baseVerdict(jobId, deliverable);
        v.expiry = block.timestamp - 1;
        bytes memory expiredSig = _sign(v, SIGNER_PK);
        vm.expectRevert(MeshukaEvaluator.ExpiredVerdict.selector);
        evaluator.evaluate(v, expiredSig);
    }

    function test_deliverableMismatchReverts() public {
        (uint256 jobId, bytes32 deliverable) = _submittedJob();
        MeshukaEvaluator.Verdict memory v = _baseVerdict(jobId, deliverable);
        v.deliverable = keccak256("other");
        bytes memory mismatchSig = _sign(v, SIGNER_PK);
        vm.expectRevert(MeshukaEvaluator.DeliverableMismatch.selector);
        evaluator.evaluate(v, mismatchSig);
        assertEq(uint8(_status(jobId)), uint8(IERC8183.JobStatus.Submitted));
    }

    function test_hookBlocksCompleteWithoutEvaluatorVerdict() public {
        address eoaEvaluator = address(0xE7A1);
        vm.prank(client);
        uint256 jobId = kernel.createJob(provider, eoaEvaluator, block.timestamp + 7 days, "direct", address(hook));
        vm.prank(client);
        kernel.setBudget(jobId, 5_000, "");
        vm.prank(client);
        kernel.fund(jobId, 5_000, "");
        vm.prank(provider);
        kernel.submit(jobId, keccak256("d"), "");

        vm.prank(eoaEvaluator);
        vm.expectRevert(MeshukaVerdictHook.CompletionNotApproved.selector);
        kernel.complete(jobId, bytes32(0), "");
        assertEq(uint8(_status(jobId)), uint8(IERC8183.JobStatus.Submitted));
    }

    function test_hookBlocksRejectWithoutEvaluatorVerdict() public {
        address eoaEvaluator = address(0xE7A1);
        vm.prank(client);
        uint256 jobId = kernel.createJob(provider, eoaEvaluator, block.timestamp + 7 days, "direct", address(hook));
        vm.prank(client);
        kernel.setBudget(jobId, 5_000, "");
        vm.prank(client);
        kernel.fund(jobId, 5_000, "");

        vm.prank(eoaEvaluator);
        vm.expectRevert(MeshukaVerdictHook.RejectionNotApproved.selector);
        kernel.reject(jobId, bytes32(0), "");
    }

    function test_clientCanRejectOpenJobThroughHook() public {
        vm.prank(client);
        uint256 jobId = kernel.createJob(provider, address(evaluator), block.timestamp + 7 days, "open", address(hook));
        vm.prank(client);
        kernel.reject(jobId, bytes32("cancel"), "");
        assertEq(uint8(_status(jobId)), uint8(IERC8183.JobStatus.Rejected));
    }

    function test_hookRejectsDirectCaller() public {
        vm.expectRevert(MeshukaVerdictHook.NotKernel.selector);
        hook.beforeAction(1, IERC8183.complete.selector, "");
    }

    function test_claimRefundAfterExpiryIsNotHookBlocked() public {
        vm.prank(client);
        uint256 jobId = kernel.createJob(provider, address(evaluator), block.timestamp + 1 days, "expiry", address(hook));
        vm.prank(client);
        kernel.setBudget(jobId, 5_000, "");
        vm.prank(client);
        kernel.fund(jobId, 5_000, "");
        vm.warp(block.timestamp + 1 days);
        kernel.claimRefund(jobId);
        assertEq(uint8(_status(jobId)), uint8(IERC8183.JobStatus.Expired));
        assertEq(token.balanceOf(client), 1_000_000_000);
    }

    function test_baseAndEthereumMainnetAllowed() public {
        (uint256 baseJobId, bytes32 baseDeliverable) = _submittedJob();
        vm.chainId(8453);
        MeshukaEvaluator.Verdict memory baseVerdict = _baseVerdict(baseJobId, baseDeliverable);
        baseVerdict.chainId = 8453;
        bytes memory baseSig = _sign(baseVerdict, SIGNER_PK);
        uint8 baseRes = evaluator.evaluate(baseVerdict, baseSig);
        assertEq(baseRes, evaluator.VERDICT_COMPLETE());
        assertEq(uint8(_status(baseJobId)), uint8(IERC8183.JobStatus.Completed));

        vm.chainId(1);
        (uint256 ethJobId, bytes32 ethDeliverable) = _submittedJob();
        MeshukaEvaluator.Verdict memory ethVerdict = _baseVerdict(ethJobId, ethDeliverable);
        ethVerdict.chainId = 1;
        ethVerdict.nonce = 2;
        ethVerdict.idempotencyKey = keccak256("idem-eth-mainnet");
        bytes memory ethSig = _sign(ethVerdict, SIGNER_PK);
        uint8 ethRes = evaluator.evaluate(ethVerdict, ethSig);
        assertEq(ethRes, evaluator.VERDICT_COMPLETE());
        assertEq(uint8(_status(ethJobId)), uint8(IERC8183.JobStatus.Completed));
    }

    function test_onlyEvaluatorMayComplete() public {
        (uint256 jobId,) = _submittedJob();
        vm.prank(client);
        vm.expectRevert(MockERC8183.Unauthorized.selector);
        kernel.complete(jobId, bytes32(0), "");
        vm.prank(provider);
        vm.expectRevert(MockERC8183.Unauthorized.selector);
        kernel.complete(jobId, bytes32(0), "");
    }

    function test_providerCannotCompleteOrReject() public {
        (uint256 jobId,) = _submittedJob();
        vm.prank(provider);
        vm.expectRevert(MockERC8183.Unauthorized.selector);
        kernel.reject(jobId, bytes32(0), "");
    }

    function testFuzz_feeCap(uint16 feeBps) public {
        (uint256 jobId, bytes32 deliverable) = _submittedJob();
        MeshukaEvaluator.Verdict memory v = _baseVerdict(jobId, deliverable);
        v.feeBps = feeBps;
        uint8 verdict = evaluator.evaluate(v, _sign(v, SIGNER_PK));
        if (feeBps <= 500) {
            assertEq(verdict, evaluator.VERDICT_COMPLETE());
            assertEq(uint8(_status(jobId)), uint8(IERC8183.JobStatus.Completed));
        } else {
            assertEq(verdict, evaluator.VERDICT_REJECT());
            assertEq(uint8(_status(jobId)), uint8(IERC8183.JobStatus.Rejected));
        }
    }

    function testFuzz_pegMustBe5000(uint256 peg) public {
        peg = bound(peg, 0, 1_000_000);
        (uint256 jobId, bytes32 deliverable) = _submittedJob();
        MeshukaEvaluator.Verdict memory v = _baseVerdict(jobId, deliverable);
        v.microUsdcPerSilver = peg;
        if (peg != 0 && v.silverAmount <= type(uint256).max / peg) {
            v.microUsdcAmount = v.silverAmount * peg;
        }
        uint8 verdict = evaluator.evaluate(v, _sign(v, SIGNER_PK));
        if (peg == 5000) {
            assertEq(verdict, evaluator.VERDICT_COMPLETE());
        } else {
            assertEq(verdict, evaluator.VERDICT_REJECT());
        }
    }

    function testFuzz_dailyCashOutCap(uint256 first, uint256 second) public {
        first = bound(first, 0, 20_000);
        second = bound(second, 0, 40_000);

        (uint256 jobId, bytes32 deliverable) = _submittedJob();
        MeshukaEvaluator.Verdict memory v = _baseVerdict(jobId, deliverable);
        v.settlement = evaluator.SETTLEMENT_REAL_WORLD();
        v.silverAmount = first;
        v.microUsdcAmount = first * 5000;
        uint8 verdict = evaluator.evaluate(v, _sign(v, SIGNER_PK));
        assertEq(verdict, evaluator.VERDICT_COMPLETE());
        assertEq(evaluator.dailyCashedOut(player, block.timestamp), first);

        (uint256 jobId2, bytes32 deliverable2) = _submittedJob();
        MeshukaEvaluator.Verdict memory v2 = _baseVerdict(jobId2, deliverable2);
        v2.settlement = evaluator.SETTLEMENT_REAL_WORLD();
        v2.silverAmount = second;
        v2.microUsdcAmount = second * 5000;
        v2.nonce = 99;
        v2.idempotencyKey = keccak256(abi.encode("second", second));
        uint8 verdict2 = evaluator.evaluate(v2, _sign(v2, SIGNER_PK));
        if (second <= 20_000 - first) {
            assertEq(verdict2, evaluator.VERDICT_COMPLETE());
            assertEq(evaluator.dailyCashedOut(player, block.timestamp), first + second);
        } else {
            assertEq(verdict2, evaluator.VERDICT_REJECT());
            assertEq(evaluator.dailyCashedOut(player, block.timestamp), first);
        }
    }

    function testFuzz_brokerNeverSettlesRealWorld(uint8 channel, uint8 settlement, uint256 silver) public {
        channel = uint8(bound(channel, 0, 3));
        settlement = uint8(bound(settlement, 0, 3));
        silver = bound(silver, 0, 20_000);

        (uint256 jobId, bytes32 deliverable) = _submittedJob();
        MeshukaEvaluator.Verdict memory v = _baseVerdict(jobId, deliverable);
        v.channel = channel;
        v.settlement = settlement;
        v.silverAmount = silver;
        v.microUsdcAmount = silver * 5000;
        uint8 verdict = evaluator.evaluate(v, _sign(v, SIGNER_PK));

        bool channelOk = channel == 0 || channel == 1;
        bool settlementOk = settlement == 0 || settlement == 1;
        bool brokerReal = channel == 1 && settlement == 1;
        if (channelOk && settlementOk && !brokerReal) {
            assertEq(verdict, evaluator.VERDICT_COMPLETE());
        } else {
            assertEq(verdict, evaluator.VERDICT_REJECT());
        }
    }

    function testFuzz_wrongSignerNeverSettles(uint256 pk) public {
        pk = bound(pk, 1, 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364140);
        vm.assume(pk != SIGNER_PK);
        (uint256 jobId, bytes32 deliverable) = _submittedJob();
        MeshukaEvaluator.Verdict memory v = _baseVerdict(jobId, deliverable);
        bytes memory wrongSig = _sign(v, pk);
        vm.expectRevert(MeshukaEvaluator.BadSignature.selector);
        evaluator.evaluate(v, wrongSig);
        assertEq(uint8(_status(jobId)), uint8(IERC8183.JobStatus.Submitted));
    }

    function testFuzz_replayNonce(uint256 nonce) public {
        (uint256 jobId, bytes32 deliverable) = _submittedJob();
        MeshukaEvaluator.Verdict memory v = _baseVerdict(jobId, deliverable);
        v.nonce = nonce;
        evaluator.evaluate(v, _sign(v, SIGNER_PK));

        (uint256 jobId2, bytes32 deliverable2) = _submittedJob();
        MeshukaEvaluator.Verdict memory v2 = _baseVerdict(jobId2, deliverable2);
        v2.nonce = nonce;
        v2.idempotencyKey = keccak256(abi.encode("fresh", nonce));
        bytes memory replaySig = _sign(v2, SIGNER_PK);
        vm.expectRevert(MeshukaEvaluator.Replay.selector);
        evaluator.evaluate(v2, replaySig);
        assertEq(uint8(_status(jobId2)), uint8(IERC8183.JobStatus.Submitted));
    }
}
