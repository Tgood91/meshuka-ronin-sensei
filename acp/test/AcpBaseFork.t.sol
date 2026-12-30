// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {AcpKernel} from "../src/AcpKernel.sol";
import {DeployAcp} from "../script/DeployAcp.s.sol";
import {IERC8183} from "meshuka/interfaces/IERC8183.sol";
import {MeshukaEvaluator} from "meshuka/MeshukaEvaluator.sol";
import {MeshukaVerdictHook} from "meshuka/MeshukaVerdictHook.sol";
import {SenseiCoordinator} from "sensei/SenseiCoordinator.sol";

/// @title AcpBaseForkReleaseGateTest
/// @notice End-to-end Base Mainnet (8453) fork release gate against real Base USDC
///         (0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913) and the real Base ERC-8004
///         Reputation Registry (0x8004BAa17C55a88189AE136b182e5fdA19dE9b63).
///         Skips cleanly when BASE_RPC_URL is not set so offline `forge test` stays green.
contract AcpBaseForkReleaseGateTest is Test {
    uint256 internal constant DEPLOYER_PK = 0xD00D;
    uint256 internal constant SIGNER_PK = 0xA11CE;
    uint256 internal constant TEN_USDC = 10_000_000; // 10 USDC (2,000 Silver * 5,000 micro-USDC)

    address internal constant BASE_USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address internal constant BASE_REPUTATION = 0x8004BAa17C55a88189AE136b182e5fdA19dE9b63;

    address internal treasury = address(0xC01D0001);
    address internal admin = address(0xAD010001);
    address internal operator = address(0x09010001);
    address internal roninProvider = address(0x20010001);
    address internal player = address(0x30010001);

    function _sign(MeshukaEvaluator evaluator, MeshukaEvaluator.Verdict memory v, uint256 pk)
        internal
        view
        returns (bytes memory)
    {
        (uint8 vv, bytes32 r, bytes32 s) = vm.sign(pk, evaluator.hashVerdict(v));
        return abi.encodePacked(r, s, vv);
    }

    function testFork_baseMainnetUsdcReleaseGates() public {
        string memory rpcUrl = vm.envOr("BASE_RPC_URL", string(""));
        if (bytes(rpcUrl).length == 0) {
            return;
        }

        vm.createSelectFork(rpcUrl);
        assertEq(block.chainid, 8453);

        DeployAcp deployerScript = new DeployAcp();
        DeployAcp.DeployedAcp memory d = deployerScript.deploy(
            DeployAcp.Config({
                deployerPk: DEPLOYER_PK,
                paymentToken: BASE_USDC,
                treasury: treasury,
                admin: admin,
                operator: operator,
                serverSigner: vm.addr(SIGNER_PK),
                roninProvider: roninProvider,
                maxBudget: TEN_USDC,
                reputation: BASE_REPUTATION
            })
        );

        AcpKernel kernel = d.kernel;
        MeshukaEvaluator evaluator = d.evaluator;
        MeshukaVerdictHook hook = d.verdictHook;
        SenseiCoordinator sensei = d.sensei;
        IERC20 usdc = IERC20(BASE_USDC);

        // Verify post-deploy wiring and custody split against live Base contracts
        assertEq(kernel.paymentToken(), BASE_USDC);
        assertEq(address(hook.reputation()), BASE_REPUTATION);
        assertEq(evaluator.owner(), admin);
        assertEq(sensei.owner(), admin);
        assertEq(sensei.treasury(), treasury);
        assertEq(sensei.operator(), operator);
        assertEq(sensei.jobHook(), address(hook));
        assertEq(evaluator.allowedClient(), address(sensei));

        // Fund SenseiCoordinator with a 40 USDC operating float via standard USDC transfer (no standing treasury allowance)
        deal(BASE_USDC, address(sensei), 4 * TEN_USDC);
        assertEq(usdc.balanceOf(address(sensei)), 4 * TEN_USDC);

        // ---- Flow 1: 10 USDC end-to-end completion paid directly to Ronin provider
        bytes32 rec1 = keccak256("base-fork-epoch-1");
        vm.startPrank(operator);
        uint256 job1 = sensei.openEpochJob(1, 8453, rec1);
        sensei.fundEpochJob(job1, TEN_USDC);
        vm.stopPrank();
        assertEq(usdc.allowance(address(sensei), address(kernel)), 0);

        vm.prank(roninProvider);
        kernel.submit(job1, rec1, "");

        MeshukaEvaluator.Verdict memory v1 = MeshukaEvaluator.Verdict({
            kernel: address(kernel),
            jobId: job1,
            deliverable: rec1,
            decision: evaluator.DECISION_COMPLETE(),
            provider: roninProvider,
            player: player,
            silverAmount: 2_000,
            microUsdcPerSilver: 5000,
            microUsdcAmount: TEN_USDC,
            feeBps: 250,
            channel: evaluator.CHANNEL_STANDARD(),
            settlement: evaluator.SETTLEMENT_IN_GAME(),
            nonce: 1,
            idempotencyKey: keccak256("fork-complete-1"),
            expiry: block.timestamp + 1 hours,
            chainId: 8453
        });

        assertEq(evaluator.evaluate(v1, _sign(evaluator, v1, SIGNER_PK)), evaluator.VERDICT_COMPLETE());
        assertEq(uint8(kernel.getJob(job1).status), uint8(IERC8183.JobStatus.Completed));
        assertEq(usdc.balanceOf(roninProvider), TEN_USDC);
        assertEq(usdc.allowance(address(sensei), address(kernel)), 0);

        // ---- Flow 2: Signed rejection refunds Sensei, admin sweeps refund to cold treasury while live escrow stays isolated
        bytes32 recLive = keccak256("base-fork-epoch-live");
        bytes32 recReject = keccak256("base-fork-epoch-reject");
        vm.startPrank(operator);
        uint256 liveJob = sensei.openEpochJob(2, 8453, recLive);
        sensei.fundEpochJob(liveJob, TEN_USDC);
        uint256 rejectJob = sensei.openEpochJob(3, 8453, recReject);
        sensei.fundEpochJob(rejectJob, TEN_USDC);
        vm.stopPrank();
        assertEq(usdc.balanceOf(address(kernel)), 2 * TEN_USDC);

        vm.prank(roninProvider);
        kernel.submit(rejectJob, recReject, "");

        MeshukaEvaluator.Verdict memory v2 = MeshukaEvaluator.Verdict({
            kernel: address(kernel),
            jobId: rejectJob,
            deliverable: recReject,
            decision: evaluator.DECISION_REJECT(),
            provider: roninProvider,
            player: player,
            silverAmount: 2_000,
            microUsdcPerSilver: 5000,
            microUsdcAmount: TEN_USDC,
            feeBps: 0,
            channel: evaluator.CHANNEL_STANDARD(),
            settlement: evaluator.SETTLEMENT_IN_GAME(),
            nonce: 2,
            idempotencyKey: keccak256("fork-reject-2"),
            expiry: block.timestamp + 1 hours,
            chainId: 8453
        });

        assertEq(evaluator.evaluate(v2, _sign(evaluator, v2, SIGNER_PK)), evaluator.VERDICT_REJECT());
        assertEq(uint8(kernel.getJob(rejectJob).status), uint8(IERC8183.JobStatus.Rejected));
        assertEq(usdc.balanceOf(address(kernel)), TEN_USDC); // liveJob untouched

        // Non-admin withdrawal rejected
        vm.prank(operator);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, operator));
        sensei.withdrawToTreasury(TEN_USDC);

        // Admin sweeps refunded 10 USDC to receive-only cold wallet
        vm.prank(admin);
        sensei.withdrawToTreasury(TEN_USDC);
        assertEq(usdc.balanceOf(treasury), TEN_USDC);
        assertEq(usdc.balanceOf(address(kernel)), TEN_USDC);

        // ---- Flow 3: Permissionless expiry refund returns liveJob escrow to Sensei, admin sweeps to cold treasury
        uint256 deadline = kernel.evaluationDeadline(liveJob);
        vm.warp(deadline);
        vm.prank(address(0x9999));
        kernel.claimRefund(liveJob);
        assertEq(uint8(kernel.getJob(liveJob).status), uint8(IERC8183.JobStatus.Expired));
        assertEq(usdc.balanceOf(address(kernel)), 0);

        vm.prank(admin);
        sensei.withdrawToTreasury(TEN_USDC);
        assertEq(usdc.balanceOf(treasury), 2 * TEN_USDC);
        assertEq(usdc.balanceOf(address(sensei)), TEN_USDC); // untouched remaining float
        assertEq(usdc.allowance(address(sensei), address(kernel)), 0);
    }
}
