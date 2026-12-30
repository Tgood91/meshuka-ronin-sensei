// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {MockUSDC} from "../src/mocks/MockUSDC.sol";
import {MockERC8183} from "../src/mocks/MockERC8183.sol";
import {MeshukaEvaluator} from "../src/MeshukaEvaluator.sol";
import {MeshukaVerdictHook} from "../src/MeshukaVerdictHook.sol";
import {IERC8183} from "../src/interfaces/IERC8183.sol";
import {IACPHook} from "../src/interfaces/IACPHook.sol";
import {IERC8004Reputation} from "../src/interfaces/IERC8004.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";

/// @dev Stands in for a Safe: approves whatever its one key signed (ERC-1271).
contract ContractWallet {
    address internal immutable key;

    constructor(address key_) {
        key = key_;
    }

    function isValidSignature(bytes32 hash, bytes calldata signature) external view returns (bytes4) {
        return ECDSA.recover(hash, signature) == key ? this.isValidSignature.selector : bytes4(0);
    }
}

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
        evaluator = new MeshukaEvaluator(IERC8183(address(kernel)), signer, address(this));
        hook = new MeshukaVerdictHook(IERC8183(address(kernel)), evaluator, address(0), IERC8004Reputation(address(0)));

        token.mint(client, 1_000_000_000);
        vm.prank(client);
        token.approve(address(kernel), type(uint256).max);
    }

    uint256 internal constant BUDGET = 100 * 5000;

    function _submittedJob() internal returns (uint256 jobId, bytes32 deliverable) {
        return _submittedJob(BUDGET);
    }

    function _submittedJob(uint256 budget) internal returns (uint256 jobId, bytes32 deliverable) {
        vm.prank(client);
        jobId = kernel.createJob(provider, address(evaluator), block.timestamp + 7 days, "meshuka", address(hook));
        vm.prank(client);
        kernel.setBudget(jobId, budget, "");
        vm.prank(client);
        kernel.fund(jobId, budget, "");
        deliverable = keccak256(abi.encode("deliverable", jobId));
        vm.prank(provider);
        kernel.submit(jobId, deliverable, "");
    }

    function _baseVerdict(uint256 jobId, bytes32 deliverable) internal view returns (MeshukaEvaluator.Verdict memory v) {
        v.kernel = address(kernel);
        v.jobId = jobId;
        v.deliverable = deliverable;
        v.decision = evaluator.DECISION_COMPLETE();
        v.provider = provider;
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

    /// @dev Sign and submit a verdict that must revert and leave the job as it was.
    function _expectRefused(MeshukaEvaluator.Verdict memory v, bytes memory err) internal {
        bytes memory sig = _sign(v, SIGNER_PK);
        vm.expectRevert(err);
        evaluator.evaluate(v, sig);
        assertEq(uint8(_status(v.jobId)), uint8(IERC8183.JobStatus.Submitted));
        assertFalse(evaluator.nonceUsed(v.nonce));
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
        assertEq(token.balanceOf(provider), BUDGET);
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

    function test_goldenCasesPegDriftReverts() public {
        (uint256 jobId, bytes32 deliverable) = _submittedJob();
        MeshukaEvaluator.Verdict memory v = _baseVerdict(jobId, deliverable);
        v.microUsdcPerSilver = 1000;
        v.microUsdcAmount = v.silverAmount * 1000;
        _expectRefused(v, abi.encodeWithSelector(MeshukaEvaluator.PolicyViolation.selector));
        assertEq(uint8(_status(jobId)), uint8(IERC8183.JobStatus.Submitted));
    }

    function test_microUsdcMismatchReverts() public {
        (uint256 jobId, bytes32 deliverable) = _submittedJob();
        MeshukaEvaluator.Verdict memory v = _baseVerdict(jobId, deliverable);
        v.microUsdcAmount = v.silverAmount * 5000 + 1;
        _expectRefused(v, abi.encodeWithSelector(MeshukaEvaluator.PolicyViolation.selector));
        assertEq(uint8(_status(jobId)), uint8(IERC8183.JobStatus.Submitted));
    }

    function test_feeAbove500BpsReverts() public {
        (uint256 jobId, bytes32 deliverable) = _submittedJob();
        MeshukaEvaluator.Verdict memory v = _baseVerdict(jobId, deliverable);
        v.feeBps = 501;
        _expectRefused(v, abi.encodeWithSelector(MeshukaEvaluator.PolicyViolation.selector));
        assertEq(uint8(_status(jobId)), uint8(IERC8183.JobStatus.Submitted));
    }

    function test_feeAt500BpsCompletes() public {
        (uint256 jobId, bytes32 deliverable) = _submittedJob();
        MeshukaEvaluator.Verdict memory v = _baseVerdict(jobId, deliverable);
        v.feeBps = 500;
        uint8 verdict = evaluator.evaluate(v, _sign(v, SIGNER_PK));
        assertEq(verdict, evaluator.VERDICT_COMPLETE());
    }

    function test_brokerRealWorldSettlementReverts() public {
        (uint256 jobId, bytes32 deliverable) = _submittedJob();
        MeshukaEvaluator.Verdict memory v = _baseVerdict(jobId, deliverable);
        v.channel = evaluator.CHANNEL_BROKER();
        v.settlement = evaluator.SETTLEMENT_REAL_WORLD();
        _expectRefused(v, abi.encodeWithSelector(MeshukaEvaluator.PolicyViolation.selector));
        assertEq(uint8(_status(jobId)), uint8(IERC8183.JobStatus.Submitted));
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

    function _cashOut(uint256 jobId, bytes32 deliverable, uint256 silver, uint256 nonce)
        internal
        view
        returns (MeshukaEvaluator.Verdict memory v)
    {
        v = _baseVerdict(jobId, deliverable);
        v.settlement = evaluator.SETTLEMENT_REAL_WORLD();
        v.silverAmount = silver;
        v.microUsdcAmount = silver * 5000;
        v.nonce = nonce;
        v.idempotencyKey = keccak256(abi.encode("cash-out", nonce));
    }

    function test_dailyCashOutCapRevertsThenSameVerdictPaysNextDay() public {
        (uint256 jobId, bytes32 deliverable) = _submittedJob(20_000 * 5000);
        MeshukaEvaluator.Verdict memory v = _cashOut(jobId, deliverable, 20_000, 1);
        assertEq(evaluator.evaluate(v, _sign(v, SIGNER_PK)), evaluator.VERDICT_COMPLETE());
        assertEq(evaluator.dailyCashedOut(player, block.timestamp), 20_000);

        (uint256 jobId2, bytes32 deliverable2) = _submittedJob(5000);
        MeshukaEvaluator.Verdict memory v2 = _cashOut(jobId2, deliverable2, 1, 2);
        v2.expiry = block.timestamp + 2 days;
        _expectRefused(v2, abi.encodeWithSelector(MeshukaEvaluator.DailyCapExceeded.selector, 0));
        assertEq(evaluator.dailyCashedOut(player, block.timestamp), 20_000);

        vm.warp(block.timestamp + 1 days);
        assertEq(evaluator.evaluate(v2, _sign(v2, SIGNER_PK)), evaluator.VERDICT_COMPLETE());
        assertEq(evaluator.dailyCashedOut(player, block.timestamp), 1);
    }

    function test_verdictMustMatchEscrowedBudget() public {
        (uint256 jobId, bytes32 deliverable) = _submittedJob(500_000_000);
        MeshukaEvaluator.Verdict memory v = _baseVerdict(jobId, deliverable);
        v.silverAmount = 1;
        v.microUsdcAmount = 5000;
        _expectRefused(v, abi.encodeWithSelector(MeshukaEvaluator.AmountMismatch.selector, 500_000_000, 5000));
        assertEq(token.balanceOf(provider), 0);
    }

    function test_unknownDecisionReverts() public {
        (uint256 jobId, bytes32 deliverable) = _submittedJob();
        MeshukaEvaluator.Verdict memory v = _baseVerdict(jobId, deliverable);
        v.decision = 3;
        _expectRefused(v, abi.encodeWithSelector(MeshukaEvaluator.PolicyViolation.selector));
    }

    function test_unsupportedChainReverts() public {
        (uint256 jobId, bytes32 deliverable) = _submittedJob();
        vm.chainId(999_999);
        MeshukaEvaluator.Verdict memory v = _baseVerdict(jobId, deliverable);
        _expectRefused(v, abi.encodeWithSelector(MeshukaEvaluator.UnsupportedChain.selector));
        vm.expectRevert(MeshukaEvaluator.UnsupportedChain.selector);
        new MeshukaEvaluator(IERC8183(address(kernel)), signer, address(this));
    }

    function test_contractWalletCanBeTheSigner() public {
        evaluator.setServerSigner(address(new ContractWallet(vm.addr(OTHER_PK))));
        (uint256 jobId, bytes32 deliverable) = _submittedJob();
        MeshukaEvaluator.Verdict memory v = _baseVerdict(jobId, deliverable);
        _expectRefused(v, abi.encodeWithSelector(MeshukaEvaluator.BadSignature.selector));
        assertEq(evaluator.evaluate(v, _sign(v, OTHER_PK)), evaluator.VERDICT_COMPLETE());
    }

    function test_domainIsReadableAndUnchanged() public view {
        (, string memory name, string memory version, uint256 chainId, address verifying,,) = evaluator.eip712Domain();
        assertEq(name, "MeshukaVerdict");
        assertEq(version, "1");
        assertEq(chainId, block.chainid);
        assertEq(verifying, address(evaluator));
        assertEq(
            evaluator.domainSeparator(),
            keccak256(
                abi.encode(
                    keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                    keccak256("MeshukaVerdict"),
                    keccak256("1"),
                    block.chainid,
                    address(evaluator)
                )
            )
        );
    }

    function test_ownershipIsTwoStepAndCannotBeRenounced() public {
        evaluator.transferOwnership(client);
        assertEq(evaluator.owner(), address(this));
        vm.prank(client);
        evaluator.acceptOwnership();
        assertEq(evaluator.owner(), client);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, address(this)));
        evaluator.setServerSigner(client);
        vm.prank(client);
        vm.expectRevert(MeshukaEvaluator.RenounceDisabled.selector);
        evaluator.renounceOwnership();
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
        if (feeBps <= 500) {
            assertEq(evaluator.evaluate(v, _sign(v, SIGNER_PK)), evaluator.VERDICT_COMPLETE());
            assertEq(uint8(_status(jobId)), uint8(IERC8183.JobStatus.Completed));
        } else {
            _expectRefused(v, abi.encodeWithSelector(MeshukaEvaluator.PolicyViolation.selector));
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
        if (peg == 5000) {
            assertEq(evaluator.evaluate(v, _sign(v, SIGNER_PK)), evaluator.VERDICT_COMPLETE());
        } else {
            _expectRefused(v, abi.encodeWithSelector(MeshukaEvaluator.PolicyViolation.selector));
        }
    }

    function testFuzz_dailyCashOutCap(uint256 first, uint256 second, bool firstInGame, bool secondInGame) public {
        first = bound(first, 1, 20_000);
        second = bound(second, 1, 40_000);

        (uint256 jobId, bytes32 deliverable) = _submittedJob(first * 5000);
        MeshukaEvaluator.Verdict memory v = _cashOut(jobId, deliverable, first, 1);
        if (firstInGame) v.settlement = evaluator.SETTLEMENT_IN_GAME();
        assertEq(evaluator.evaluate(v, _sign(v, SIGNER_PK)), evaluator.VERDICT_COMPLETE());
        assertEq(evaluator.dailyCashedOut(player, block.timestamp), first);

        (uint256 jobId2, bytes32 deliverable2) = _submittedJob(second * 5000);
        MeshukaEvaluator.Verdict memory v2 = _cashOut(jobId2, deliverable2, second, 2);
        if (secondInGame) v2.settlement = evaluator.SETTLEMENT_IN_GAME();
        if (second <= 20_000 - first) {
            assertEq(evaluator.evaluate(v2, _sign(v2, SIGNER_PK)), evaluator.VERDICT_COMPLETE());
            assertEq(evaluator.dailyCashedOut(player, block.timestamp), first + second);
        } else {
            _expectRefused(v2, abi.encodeWithSelector(MeshukaEvaluator.DailyCapExceeded.selector, 20_000 - first));
            assertEq(evaluator.dailyCashedOut(player, block.timestamp), first);
        }
    }

    function test_providerMismatchRevertsOnCompleteAndReject() public {
        (uint256 jobId, bytes32 deliverable) = _submittedJob();
        MeshukaEvaluator.Verdict memory v = _baseVerdict(jobId, deliverable);
        v.provider = address(0xBAD1);
        _expectRefused(v, abi.encodeWithSelector(MeshukaEvaluator.PolicyViolation.selector));

        v.decision = evaluator.DECISION_REJECT();
        _expectRefused(v, abi.encodeWithSelector(MeshukaEvaluator.PolicyViolation.selector));
    }

    function test_allowedClientBlocksForeignJobs() public {
        evaluator.bindAllowedClient(address(0x5E45));
        (uint256 jobId, bytes32 deliverable) = _submittedJob();
        MeshukaEvaluator.Verdict memory v = _baseVerdict(jobId, deliverable);
        _expectRefused(v, abi.encodeWithSelector(MeshukaEvaluator.UnauthorizedClient.selector));

        vm.expectRevert(MeshukaEvaluator.AlreadyBound.selector);
        evaluator.bindAllowedClient(client);

        evaluator.setAllowedClient(client);
        assertEq(evaluator.evaluate(v, _sign(v, SIGNER_PK)), evaluator.VERDICT_COMPLETE());
    }

    function test_deployerCannotBindClientOnceOwnerHasChosen() public {
        address owner = address(0x5AFE);
        MeshukaEvaluator fresh = new MeshukaEvaluator(evaluator.kernel(), evaluator.serverSigner(), owner);
        fresh.bindAllowedClient(client);

        vm.prank(owner);
        fresh.setAllowedClient(address(0));
        vm.expectRevert(MeshukaEvaluator.AlreadyBound.selector);
        fresh.bindAllowedClient(address(0xE711));
        assertEq(fresh.allowedClient(), address(0));

        // The owner's own choice before any binding also ends the deployer's turn.
        fresh = new MeshukaEvaluator(evaluator.kernel(), evaluator.serverSigner(), owner);
        vm.prank(owner);
        fresh.setAllowedClient(address(0));
        vm.expectRevert(MeshukaEvaluator.AlreadyBound.selector);
        fresh.bindAllowedClient(address(0xE711));
    }

    function test_inGameSilverAboveCapReverts() public {
        uint256 tooMuchSilver = 20_001;
        (uint256 jobId, bytes32 deliverable) = _submittedJob(tooMuchSilver * 5000);
        MeshukaEvaluator.Verdict memory v = _baseVerdict(jobId, deliverable);
        v.silverAmount = tooMuchSilver;
        v.microUsdcAmount = tooMuchSilver * 5000;
        _expectRefused(v, abi.encodeWithSelector(MeshukaEvaluator.DailyCapExceeded.selector, 20_000));
    }

    function test_inGameAndRealWorldShareThePlayerDailyCap() public {
        (uint256 jobId, bytes32 deliverable) = _submittedJob(15_000 * 5000);
        MeshukaEvaluator.Verdict memory v = _cashOut(jobId, deliverable, 15_000, 1);
        v.settlement = evaluator.SETTLEMENT_IN_GAME();
        evaluator.evaluate(v, _sign(v, SIGNER_PK));
        assertEq(evaluator.dailyCashedOut(player, block.timestamp), 15_000);

        (jobId, deliverable) = _submittedJob(5_000 * 5000);
        v = _cashOut(jobId, deliverable, 5_000, 2);
        evaluator.evaluate(v, _sign(v, SIGNER_PK));
        assertEq(evaluator.dailyCashedOut(player, block.timestamp), 20_000);

        // The cap is used up for this player, by either route, but not for another player.
        (jobId, deliverable) = _submittedJob(5000);
        v = _cashOut(jobId, deliverable, 1, 3);
        _expectRefused(v, abi.encodeWithSelector(MeshukaEvaluator.DailyCapExceeded.selector, 0));
        v.settlement = evaluator.SETTLEMENT_IN_GAME();
        _expectRefused(v, abi.encodeWithSelector(MeshukaEvaluator.DailyCapExceeded.selector, 0));
        v.player = address(0xB0B);
        assertEq(evaluator.evaluate(v, _sign(v, SIGNER_PK)), evaluator.VERDICT_COMPLETE());
        assertEq(evaluator.dailyCashedOut(address(0xB0B), block.timestamp), 1);
    }

    function test_completeMustNameAPlayer() public {
        (uint256 jobId, bytes32 deliverable) = _submittedJob();
        MeshukaEvaluator.Verdict memory v = _baseVerdict(jobId, deliverable);
        v.player = address(0);
        _expectRefused(v, abi.encodeWithSelector(MeshukaEvaluator.PolicyViolation.selector));
        v.settlement = evaluator.SETTLEMENT_REAL_WORLD();
        _expectRefused(v, abi.encodeWithSelector(MeshukaEvaluator.PolicyViolation.selector));

        // A reject pays nobody, so it needs no player and uses none of the cap.
        v.decision = evaluator.DECISION_REJECT();
        assertEq(evaluator.evaluate(v, _sign(v, SIGNER_PK)), evaluator.VERDICT_REJECT());
        assertEq(evaluator.dailyCashedOut(address(0), block.timestamp), 0);
    }

    function test_globalDailyCapRevertsThenPaysNextDay() public {
        token.mint(client, 2_000_000_000);
        uint256 batchBudget = 20_000 * 5000; // 100 USDC per job; 10 jobs hit 1,000 USDC global daily cap
        for (uint256 i = 1; i <= 10; i++) {
            (uint256 jid, bytes32 deliv) = _submittedJob(batchBudget);
            MeshukaEvaluator.Verdict memory v = _baseVerdict(jid, deliv);
            v.player = address(uint160(0x5000 + i)); // each player may use a full 100 USDC a day
            v.silverAmount = 20_000;
            v.microUsdcAmount = batchBudget;
            v.nonce = 100 + i;
            v.idempotencyKey = keccak256(abi.encode("global-cap", i));
            assertEq(evaluator.evaluate(v, _sign(v, SIGNER_PK)), evaluator.VERDICT_COMPLETE());
        }
        assertEq(evaluator.dailyGlobalPayout(block.timestamp), evaluator.DAILY_GLOBAL_CAP_MICRO_USDC());

        (uint256 extraJobId, bytes32 extraDeliv) = _submittedJob(5000);
        MeshukaEvaluator.Verdict memory extra = _baseVerdict(extraJobId, extraDeliv);
        extra.silverAmount = 1;
        extra.microUsdcAmount = 5000;
        extra.nonce = 999;
        extra.idempotencyKey = keccak256("global-cap-extra");
        extra.expiry = block.timestamp + 2 days;
        _expectRefused(extra, abi.encodeWithSelector(MeshukaEvaluator.GlobalDailyCapExceeded.selector, 0));

        vm.warp(block.timestamp + 1 days);
        assertEq(evaluator.evaluate(extra, _sign(extra, SIGNER_PK)), evaluator.VERDICT_COMPLETE());
        assertEq(evaluator.dailyGlobalPayout(block.timestamp), 5000);
    }

    function test_hookZeroAddressReverts() public {
        vm.expectRevert(MeshukaVerdictHook.ZeroAddress.selector);
        new MeshukaVerdictHook(IERC8183(address(0)), evaluator, address(0), IERC8004Reputation(address(0)));

        vm.expectRevert(MeshukaVerdictHook.ZeroAddress.selector);
        new MeshukaVerdictHook(IERC8183(address(kernel)), MeshukaEvaluator(address(0)), address(0), IERC8004Reputation(address(0)));
    }

    function testFuzz_onlyTheExactBudgetIsReleased(uint256 silver, uint256 budget) public {
        silver = bound(silver, 1, 20_000);
        budget = bound(budget, 1, 1_000_000_000);
        if (budget % 2 == 0) budget = silver * 5000;
        (uint256 jobId, bytes32 deliverable) = _submittedJob(budget);
        MeshukaEvaluator.Verdict memory v = _baseVerdict(jobId, deliverable);
        v.silverAmount = silver;
        v.microUsdcAmount = silver * 5000;
        if (budget == silver * 5000) {
            evaluator.evaluate(v, _sign(v, SIGNER_PK));
            assertEq(token.balanceOf(provider), budget);
        } else {
            _expectRefused(v, abi.encodeWithSelector(MeshukaEvaluator.AmountMismatch.selector, budget, silver * 5000));
        }
    }

    function testFuzz_brokerNeverSettlesRealWorld(uint8 channel, uint8 settlement, uint256 silver) public {
        channel = uint8(bound(channel, 0, 3));
        settlement = uint8(bound(settlement, 0, 3));
        silver = bound(silver, 1, 20_000);

        (uint256 jobId, bytes32 deliverable) = _submittedJob(silver * 5000);
        MeshukaEvaluator.Verdict memory v = _baseVerdict(jobId, deliverable);
        v.channel = channel;
        v.settlement = settlement;
        v.silverAmount = silver;
        v.microUsdcAmount = silver * 5000;

        bool channelOk = channel == 0 || channel == 1;
        bool settlementOk = settlement == 0 || settlement == 1;
        bool brokerReal = channel == 1 && settlement == 1;
        if (channelOk && settlementOk && !brokerReal) {
            assertEq(evaluator.evaluate(v, _sign(v, SIGNER_PK)), evaluator.VERDICT_COMPLETE());
        } else {
            _expectRefused(v, abi.encodeWithSelector(MeshukaEvaluator.PolicyViolation.selector));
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
