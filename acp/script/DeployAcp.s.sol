// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Script, console2} from "forge-std/Script.sol";
import {AcpKernel} from "../src/AcpKernel.sol";
import {MeshukaEvaluator} from "meshuka/MeshukaEvaluator.sol";
import {MeshukaVerdictHook} from "meshuka/MeshukaVerdictHook.sol";
import {IERC8004Reputation} from "meshuka/interfaces/IERC8004.sol";
import {SenseiCoordinator} from "sensei/SenseiCoordinator.sol";

interface IERC20Decimals {
    function decimals() external view returns (uint8);
}

/// @title DeployAcp
/// @notice Deploys the ACP contracts (AcpKernel, MeshukaEvaluator, MeshukaVerdictHook,
///         SenseiCoordinator) and starts handing ownership to ACP_OWNER.
///
/// Required env:
///   DEPLOYER_PRIVATE_KEY — funded burner key, used only to deploy
///   SERVER_SIGNER        — signs Meshuka verdicts (a key or an ERC-1271 contract)
///   RONIN_PROVIDER       — submits records and receives payment
///   ACP_OWNER            — final owner of the evaluator and Sensei (use a Safe)
/// These four addresses must all be different.
///
/// Optional on Base Mainnet and Base Sepolia, required elsewhere:
///   PAYMENT_TOKEN        — defaults to Circle's USDC on that network
///   REPUTATION_REGISTRY  — defaults to the shared ERC-8004 reputation registry.
///                          Set to the zero address to turn reputation off.
///
/// After this runs, ACP_OWNER must call acceptOwnership() on the evaluator and on Sensei.
contract DeployAcp is Script {
    uint256 public constant BASE_MAINNET = 8453;
    address public constant BASE_MAINNET_USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address public constant BASE_REPUTATION_REGISTRY = 0x8004BAa17C55a88189AE136b182e5fdA19dE9b63;
    address public constant BASE_IDENTITY_REGISTRY = 0x8004A169FB4a3325136EB29fA0ceB6D2e539a432;

    uint256 public constant BASE_SEPOLIA = 84532;
    address public constant BASE_SEPOLIA_USDC = 0x036CbD53842c5426634e7929541eC2318f3dCF7e;
    address public constant BASE_SEPOLIA_REPUTATION_REGISTRY = 0x8004B663056A597Dffe9eCcC1965A193B7388713;
    address public constant BASE_SEPOLIA_IDENTITY_REGISTRY = 0x8004A818BFB912233c491871b3d84c89A494BD9e;

    struct Config {
        uint256 deployerPk;
        address paymentToken;
        address serverSigner;
        address roninProvider;
        address owner;
        address reputation;
    }

    struct DeployedAcp {
        AcpKernel kernel;
        MeshukaEvaluator evaluator;
        MeshukaVerdictHook verdictHook;
        SenseiCoordinator sensei;
    }

    function run() external returns (DeployedAcp memory) {
        (address usdc, address reputation, address identity) = defaults(block.chainid);
        bool known = identity != address(0);
        return deploy(
            Config({
                deployerPk: vm.envUint("DEPLOYER_PRIVATE_KEY"),
                paymentToken: known ? vm.envOr("PAYMENT_TOKEN", usdc) : vm.envAddress("PAYMENT_TOKEN"),
                serverSigner: vm.envAddress("SERVER_SIGNER"),
                roninProvider: vm.envAddress("RONIN_PROVIDER"),
                owner: vm.envAddress("ACP_OWNER"),
                reputation: known
                    ? vm.envOr("REPUTATION_REGISTRY", reputation)
                    : vm.envAddress("REPUTATION_REGISTRY")
            })
        );
    }

    /// @notice USDC and the shared ERC-8004 registries for a network, or zeros if it has no defaults.
    function defaults(uint256 chainId)
        public
        pure
        returns (address usdc, address reputation, address identity)
    {
        if (chainId == BASE_MAINNET) return (BASE_MAINNET_USDC, BASE_REPUTATION_REGISTRY, BASE_IDENTITY_REGISTRY);
        if (chainId == BASE_SEPOLIA) {
            return (BASE_SEPOLIA_USDC, BASE_SEPOLIA_REPUTATION_REGISTRY, BASE_SEPOLIA_IDENTITY_REGISTRY);
        }
    }

    function deploy(Config memory c) public returns (DeployedAcp memory d) {
        address deployer = vm.addr(c.deployerPk);
        _validate(c, deployer);

        vm.startBroadcast(c.deployerPk);
        d.kernel = new AcpKernel(c.paymentToken);
        d.evaluator = new MeshukaEvaluator(d.kernel, c.serverSigner);
        d.sensei = new SenseiCoordinator(address(d.kernel), c.roninProvider, address(d.evaluator));
        d.verdictHook = new MeshukaVerdictHook(
            d.kernel, d.evaluator, address(d.sensei), IERC8004Reputation(c.reputation)
        );
        d.sensei.setJobHook(address(d.verdictHook));
        d.sensei.setPaymentToken(c.paymentToken);
        d.evaluator.transferOwnership(c.owner);
        d.sensei.transferOwnership(c.owner);
        vm.stopBroadcast();

        // Post-deploy wiring invariants
        require(d.kernel.paymentToken() == c.paymentToken, "kernel token mismatch");
        require(address(d.evaluator.kernel()) == address(d.kernel), "evaluator kernel mismatch");
        require(d.evaluator.serverSigner() == c.serverSigner, "signer mismatch");
        require(d.evaluator.pendingOwner() == c.owner, "evaluator owner mismatch");
        require(address(d.verdictHook.kernel()) == address(d.kernel), "hook kernel mismatch");
        require(address(d.verdictHook.evaluator()) == address(d.evaluator), "hook evaluator mismatch");
        require(d.verdictHook.recordClient() == address(d.sensei), "hook client mismatch");
        require(address(d.verdictHook.reputation()) == c.reputation, "hook reputation mismatch");
        require(address(d.sensei.kernel()) == address(d.kernel), "sensei kernel mismatch");
        require(d.sensei.roninProvider() == c.roninProvider, "ronin provider mismatch");
        require(d.sensei.meshukaEvaluator() == address(d.evaluator), "sensei evaluator mismatch");
        require(d.sensei.jobHook() == address(d.verdictHook), "sensei hook mismatch");
        require(address(d.sensei.paymentToken()) == c.paymentToken, "sensei token mismatch");
        require(d.sensei.pendingOwner() == c.owner, "sensei owner mismatch");

        console2.log("=== ACP deployment ===");
        console2.log("Chain ID:           ", block.chainid);
        console2.log("Deployer:           ", deployer);
        console2.log("Payment Token:      ", c.paymentToken);
        console2.log("Server Signer:      ", c.serverSigner);
        console2.log("Ronin Provider:     ", c.roninProvider);
        console2.log("Reputation Registry:", c.reputation);
        console2.log("AcpKernel:          ", address(d.kernel));
        console2.log("MeshukaEvaluator:   ", address(d.evaluator));
        console2.log("MeshukaVerdictHook: ", address(d.verdictHook));
        console2.log("SenseiCoordinator:  ", address(d.sensei));
        console2.log("NEXT: acceptOwnership() on the evaluator and Sensei from", c.owner);
    }

    function _validate(Config memory c, address deployer) internal view {
        require(c.serverSigner != address(0), "SERVER_SIGNER zero");
        require(c.roninProvider != address(0), "RONIN_PROVIDER zero");
        require(c.owner != address(0), "ACP_OWNER zero");
        require(c.serverSigner != deployer, "SERVER_SIGNER is the deployer");
        require(c.roninProvider != deployer, "RONIN_PROVIDER is the deployer");
        require(c.owner != deployer, "ACP_OWNER is the deployer");
        require(c.serverSigner != c.roninProvider, "SERVER_SIGNER is RONIN_PROVIDER");
        require(c.owner != c.serverSigner, "ACP_OWNER is SERVER_SIGNER");
        require(c.owner != c.roninProvider, "ACP_OWNER is RONIN_PROVIDER");

        require(c.paymentToken.code.length != 0, "PAYMENT_TOKEN has no code on this chain");
        require(IERC20Decimals(c.paymentToken).decimals() == 6, "PAYMENT_TOKEN must have 6 decimals");
        if (c.reputation == address(0)) return;
        require(c.reputation.code.length != 0, "REPUTATION_REGISTRY has no code on this chain");
        (,, address identity) = defaults(block.chainid);
        if (identity != address(0)) {
            require(
                IERC8004Reputation(c.reputation).getIdentityRegistry() == identity,
                "REPUTATION_REGISTRY uses another identity registry"
            );
        }
    }
}
