// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {AcpKernel} from "../src/AcpKernel.sol";
import {IERC8183} from "meshuka/interfaces/IERC8183.sol";
import {IACPHook} from "meshuka/interfaces/IACPHook.sol";
import {MeshukaEvaluator} from "meshuka/MeshukaEvaluator.sol";
import {MeshukaVerdictHook} from "meshuka/MeshukaVerdictHook.sol";
import {MockUSDC} from "meshuka/mocks/MockUSDC.sol";
import {IdentityRegistry} from "ronin/IdentityRegistry.sol";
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
    address internal serverSigner;
    address internal roninProvider = address(0x2001);
    address internal player = address(0x3001);

    MockUSDC internal usdc;
    AcpKernel internal kernel;
    MeshukaEvaluator internal evaluator;
    MeshukaVerdictHook internal hook;
    SenseiCoordinator internal sensei;
    IdentityRegistry internal registry;

    function setUp() public {
        vm.chainId(8453); // Base Mainnet
        serverSigner = vm.addr(SIGNER_PK);

        usdc = new MockUSDC();
        kernel = new AcpKernel(address(usdc));
        evaluator = new MeshukaEvaluator(kernel, serverSigner);
        hook = new MeshukaVerdictHook(kernel, evaluator);
        sensei = new SenseiCoordinator(address(kernel), roninProvider, address(evaluator));
        sensei.setJobHook(address(hook));
        sensei.setPaymentToken(address(usdc));
        registry = new IdentityRegistry();

        usdc.mint(address(sensei), 1_000_000_000);
    }

    function _sign(MeshukaEvaluator.Verdict memory v, uint256 pk) internal view returns (bytes memory) {
        bytes32 digest = evaluator.hashVerdict(v);
        (uint8 vv, bytes32 r, bytes32 s) = vm.sign(pk, digest);
        return abi.encodePacked(r, s, vv);
    }

    function test_endToEndBaseMainnetSenseiRoninMeshukaComplete() public {
        uint256 roninAgentId = registry.register("ipfs://ronin");
        assertEq(roninAgentId, 0);

        bytes32 recordHash = keccak256("epoch-1-base-record");
        uint256 jobId = sensei.openEpochJob(1, 8453, recordHash);
        uint256 budget = 50_000; // 10 Silver * 5000 micro-USDC
        sensei.fundEpochJob(jobId, budget);

        vm.prank(roninProvider);
        kernel.submit(jobId, recordHash, "");
        assertTrue(sensei.deliverableMatches(jobId));

        MeshukaEvaluator.Verdict memory v = MeshukaEvaluator.Verdict({
            kernel: address(kernel),
            jobId: jobId,
            deliverable: recordHash,
            decision: evaluator.DECISION_COMPLETE(),
            player: player,
            silverAmount: 10,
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
    }

    function test_endToEndBaseMainnetPolicyRejectRefundsSensei() public {
        bytes32 recordHash = keccak256("epoch-2-base-record");
        uint256 jobId = sensei.openEpochJob(2, 8453, recordHash);
        uint256 budget = 50_000;
        uint256 senseiBefore = usdc.balanceOf(address(sensei));
        sensei.fundEpochJob(jobId, budget);

        vm.prank(roninProvider);
        kernel.submit(jobId, recordHash, "");

        MeshukaEvaluator.Verdict memory v = MeshukaEvaluator.Verdict({
            kernel: address(kernel),
            jobId: jobId,
            deliverable: recordHash,
            decision: evaluator.DECISION_COMPLETE(),
            player: player,
            silverAmount: 10,
            microUsdcPerSilver: 5000,
            microUsdcAmount: budget,
            feeBps: 501, // exceeds MAX_FEE_BPS -> evaluator rejects
            channel: evaluator.CHANNEL_STANDARD(),
            settlement: evaluator.SETTLEMENT_IN_GAME(),
            nonce: 2,
            idempotencyKey: keccak256("e2e-reject-2"),
            expiry: block.timestamp + 1 hours,
            chainId: 8453
        });

        uint8 res = evaluator.evaluate(v, _sign(v, SIGNER_PK));
        assertEq(res, evaluator.VERDICT_REJECT());
        assertEq(uint8(kernel.getJob(jobId).status), uint8(IERC8183.JobStatus.Rejected));
        assertEq(usdc.balanceOf(address(sensei)), senseiBefore);
    }

    function test_feeOnTransferTokenIsRejected() public {
        FeeOnTransferToken fot = new FeeOnTransferToken();
        AcpKernel fotKernel = new AcpKernel(address(fot));
        fot.mint(address(this), 1_000);
        uint256 jobId = fotKernel.createJob(roninProvider, address(evaluator), block.timestamp + 1 days, "fot", address(0));
        fotKernel.setBudget(jobId, 100, "");
        fot.approve(address(fotKernel), 100);
        vm.expectRevert(AcpKernel.FeeOnTransferNotSupported.selector);
        fotKernel.fund(jobId, 100, "");
    }

    function test_reentrantHookIsBlocked() public {
        ReentrantHook badHook = new ReentrantHook(kernel);
        uint256 jobId = kernel.createJob(roninProvider, address(evaluator), block.timestamp + 1 days, "reent", address(badHook));
        vm.expectRevert(AcpKernel.Reentrancy.selector);
        kernel.setBudget(jobId, 100, "");
    }

    function test_zeroPaymentTokenReverts() public {
        vm.expectRevert(AcpKernel.ZeroAddress.selector);
        new AcpKernel(address(0));
    }

    function testFuzz_escrowRoundTripCompleteOrRefund(uint256 silver, bool shouldComplete) public {
        silver = bound(silver, 1, 20_000);
        uint256 budget = silver * 5000;
        bytes32 recordHash = keccak256(abi.encode(silver, shouldComplete));
        uint256 epoch = (silver % 6) + 1;

        uint256 jobId = sensei.openEpochJob(epoch, 8453, recordHash);
        uint256 senseiBefore = usdc.balanceOf(address(sensei));
        uint256 roninBefore = usdc.balanceOf(roninProvider);
        sensei.fundEpochJob(jobId, budget);

        vm.prank(roninProvider);
        kernel.submit(jobId, recordHash, "");

        MeshukaEvaluator.Verdict memory v = MeshukaEvaluator.Verdict({
            kernel: address(kernel),
            jobId: jobId,
            deliverable: recordHash,
            decision: shouldComplete ? evaluator.DECISION_COMPLETE() : evaluator.DECISION_REJECT(),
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
        if (shouldComplete) {
            assertEq(usdc.balanceOf(roninProvider), roninBefore + budget);
            assertEq(usdc.balanceOf(address(sensei)), senseiBefore - budget);
        } else {
            assertEq(usdc.balanceOf(roninProvider), roninBefore);
            assertEq(usdc.balanceOf(address(sensei)), senseiBefore);
        }
    }

    function testFuzz_claimRefundAfterExpiryAlwaysReturnsEscrow(uint256 budget, uint256 extraDelay) public {
        budget = bound(budget, 1, 100_000_000);
        extraDelay = bound(extraDelay, 0, 365 days);

        bytes32 recordHash = keccak256(abi.encode("expire", budget, extraDelay));
        uint256 jobId = sensei.openEpochJob(1, 8453, recordHash);
        uint256 senseiBefore = usdc.balanceOf(address(sensei));
        sensei.fundEpochJob(jobId, budget);

        uint256 expiredAt = kernel.getJob(jobId).expiredAt;
        vm.warp(expiredAt + extraDelay);
        kernel.claimRefund(jobId);

        assertEq(uint8(kernel.getJob(jobId).status), uint8(IERC8183.JobStatus.Expired));
        assertEq(usdc.balanceOf(address(sensei)), senseiBefore);
    }
}
