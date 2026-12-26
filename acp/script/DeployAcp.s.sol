// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Script, console2} from "forge-std/Script.sol";
import {AcpKernel} from "../src/AcpKernel.sol";
import {MeshukaEvaluator} from "meshuka/MeshukaEvaluator.sol";
import {MeshukaVerdictHook} from "meshuka/MeshukaVerdictHook.sol";
import {IdentityRegistry} from "ronin/IdentityRegistry.sol";
import {SenseiCoordinator} from "sensei/SenseiCoordinator.sol";

/// @title DeployAcp
/// @notice Deploys the 3 custom ACP AI agent contracts (Meshuka, Ronin, Sensei)
///         plus the production ERC-8183 AcpKernel wired to Base Mainnet USDC.
///
/// Required env:
///   DEPLOYER_PRIVATE_KEY — funded EOA private key (0x-prefixed or hex)
/// Optional env:
///   PAYMENT_TOKEN        — defaults to Base Mainnet USDC (0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913)
///   SERVER_SIGNER        — defaults to deployer EOA
///   RONIN_PROVIDER       — defaults to deployer EOA
contract DeployAcp is Script {
    address public constant BASE_MAINNET_USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;

    struct DeployedAcp {
        AcpKernel kernel;
        MeshukaEvaluator evaluator;
        MeshukaVerdictHook verdictHook;
        SenseiCoordinator sensei;
        IdentityRegistry roninRegistry;
    }

    function run() external returns (DeployedAcp memory deployed) {
        uint256 deployerPk = vm.envUint("DEPLOYER_PRIVATE_KEY");
        address deployer = vm.addr(deployerPk);

        address paymentToken = vm.envOr("PAYMENT_TOKEN", BASE_MAINNET_USDC);
        address serverSigner = vm.envOr("SERVER_SIGNER", deployer);
        address roninProvider = vm.envOr("RONIN_PROVIDER", deployer);

        require(paymentToken != address(0), "PAYMENT_TOKEN zero");
        require(serverSigner != address(0), "SERVER_SIGNER zero");
        require(roninProvider != address(0), "RONIN_PROVIDER zero");

        vm.startBroadcast(deployerPk);

        deployed.kernel = new AcpKernel(paymentToken);
        deployed.evaluator = new MeshukaEvaluator(deployed.kernel, serverSigner);
        deployed.verdictHook = new MeshukaVerdictHook(deployed.kernel, deployed.evaluator);
        deployed.sensei = new SenseiCoordinator(address(deployed.kernel), roninProvider, address(deployed.evaluator));
        deployed.sensei.setJobHook(address(deployed.verdictHook));
        deployed.sensei.setPaymentToken(paymentToken);
        deployed.roninRegistry = new IdentityRegistry();

        vm.stopBroadcast();

        // Post-deploy wiring invariants
        require(deployed.kernel.paymentToken() == paymentToken, "kernel token mismatch");
        require(address(deployed.evaluator.kernel()) == address(deployed.kernel), "evaluator kernel mismatch");
        require(deployed.evaluator.serverSigner() == serverSigner, "signer mismatch");
        require(address(deployed.verdictHook.kernel()) == address(deployed.kernel), "hook kernel mismatch");
        require(address(deployed.verdictHook.evaluator()) == address(deployed.evaluator), "hook evaluator mismatch");
        require(address(deployed.sensei.kernel()) == address(deployed.kernel), "sensei kernel mismatch");
        require(deployed.sensei.roninProvider() == roninProvider, "ronin provider mismatch");
        require(deployed.sensei.meshukaEvaluator() == address(deployed.evaluator), "sensei evaluator mismatch");
        require(deployed.sensei.jobHook() == address(deployed.verdictHook), "sensei hook mismatch");
        require(address(deployed.sensei.paymentToken()) == paymentToken, "sensei token mismatch");

        console2.log("=== ACP Deployment Complete ===");
        console2.log("Chain ID:          ", block.chainid);
        console2.log("Deployer:          ", deployer);
        console2.log("Payment Token:     ", paymentToken);
        console2.log("Server Signer:     ", serverSigner);
        console2.log("Ronin Provider:    ", roninProvider);
        console2.log("AcpKernel:         ", address(deployed.kernel));
        console2.log("MeshukaEvaluator:  ", address(deployed.evaluator));
        console2.log("MeshukaVerdictHook:", address(deployed.verdictHook));
        console2.log("SenseiCoordinator: ", address(deployed.sensei));
        console2.log("IdentityRegistry:  ", address(deployed.roninRegistry));
    }
}
