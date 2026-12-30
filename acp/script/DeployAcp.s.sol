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
/// @notice Deploys the ACP contracts (AcpKernel, MeshukaEvaluator, SenseiCoordinator,
///         MeshukaVerdictHook) with direct Ownable2Step ownership on ADMIN_ADDRESS and
///         an immutable receive-only cold-wallet TREASURY_ADDRESS.
///
/// Required env (no fallbacks on roles — fails closed if missing or colliding):
///   TREASURY_ADDRESS     — immutable non-custodial cold wallet public address (receive-only; NO key here)
///   ADMIN_ADDRESS        — separate admin address owning MeshukaEvaluator and SenseiCoordinator (Ownable2Step)
///   OPERATOR_ADDRESS     — hot server operator key for routine SenseiCoordinator job execution
///   SERVER_SIGNER        — signs Meshuka verdicts (an EOA or ERC-1271 contract such as a Safe)
///   RONIN_PROVIDER       — submits records and receives payment
///   MAX_BUDGET           — per-job USDC cap in micro-USDC (1 .. 100000000, e.g. 10000000 = 10 USDC)
///
/// Signer:
///   Prefer Foundry encrypted keystore (`--account deployer`) or hardware wallet (`--ledger`/`--trezor`).
///   Optionally, `DEPLOYER_PRIVATE_KEY` may be set in env instead; deployer receives zero post-deploy roles.
///
/// Filled in on Base Mainnet and Base Sepolia, required elsewhere:
///   PAYMENT_TOKEN        — always Circle's USDC on those two networks
///   REPUTATION_REGISTRY  — defaults to the shared ERC-8004 reputation registry there.
///                          Set to address(0) to disable reputation writes.
contract DeployAcp is Script {
    uint256 public constant BASE_MAINNET = 8453;
    address public constant BASE_MAINNET_USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address public constant BASE_REPUTATION_REGISTRY = 0x8004BAa17C55a88189AE136b182e5fdA19dE9b63;
    address public constant BASE_IDENTITY_REGISTRY = 0x8004A169FB4a3325136EB29fA0ceB6D2e539a432;

    uint256 public constant BASE_SEPOLIA = 84532;
    address public constant BASE_SEPOLIA_USDC = 0x036CbD53842c5426634e7929541eC2318f3dCF7e;
    address public constant BASE_SEPOLIA_REPUTATION_REGISTRY = 0x8004B663056A597Dffe9eCcC1965A193B7388713;
    address public constant BASE_SEPOLIA_IDENTITY_REGISTRY = 0x8004A818BFB912233c491871b3d84c89A494BD9e;

    uint256 public constant MAX_ALLOWED_BUDGET = 100_000_000; // 100 USDC (20,000 Silver * 5,000 micro-USDC)

    struct Config {
        uint256 deployerPk; // 0 = use CLI signer (--account deployer / --ledger)
        address paymentToken;
        address treasury;
        address admin;
        address operator;
        address serverSigner;
        address roninProvider;
        uint256 maxBudget;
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
                deployerPk: vm.envOr("DEPLOYER_PRIVATE_KEY", uint256(0)),
                paymentToken: known ? usdc : vm.envAddress("PAYMENT_TOKEN"),
                treasury: vm.envAddress("TREASURY_ADDRESS"),
                admin: vm.envAddress("ADMIN_ADDRESS"),
                operator: vm.envAddress("OPERATOR_ADDRESS"),
                serverSigner: vm.envAddress("SERVER_SIGNER"),
                roninProvider: vm.envAddress("RONIN_PROVIDER"),
                maxBudget: vm.envUint("MAX_BUDGET"),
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
        address deployer = c.deployerPk != 0 ? vm.addr(c.deployerPk) : msg.sender;
        _validate(c, deployer);

        if (c.deployerPk != 0) {
            vm.startBroadcast(c.deployerPk);
        } else {
            vm.startBroadcast();
        }
        d.kernel = new AcpKernel(c.paymentToken);
        d.evaluator = new MeshukaEvaluator(d.kernel, c.serverSigner, c.admin);
        d.sensei = new SenseiCoordinator(
            address(d.kernel),
            c.roninProvider,
            address(d.evaluator),
            address(0),
            c.treasury,
            c.admin,
            c.operator,
            c.maxBudget
        );
        d.verdictHook = new MeshukaVerdictHook(
            d.kernel, d.evaluator, address(d.sensei), IERC8004Reputation(c.reputation)
        );
        d.sensei.bindJobHook(address(d.verdictHook));
        d.evaluator.bindAllowedClient(address(d.sensei));
        vm.stopBroadcast();

        // Post-deploy wiring & custody invariants
        require(d.kernel.paymentToken() == c.paymentToken, "kernel token mismatch");
        require(address(d.evaluator.kernel()) == address(d.kernel), "evaluator kernel mismatch");
        require(d.evaluator.owner() == c.admin, "evaluator owner mismatch");
        require(d.evaluator.serverSigner() == c.serverSigner, "signer mismatch");
        require(d.evaluator.allowedClient() == address(d.sensei), "allowedClient mismatch");
        require(address(d.verdictHook.kernel()) == address(d.kernel), "hook kernel mismatch");
        require(address(d.verdictHook.evaluator()) == address(d.evaluator), "hook evaluator mismatch");
        require(d.verdictHook.recordClient() == address(d.sensei), "hook client mismatch");
        require(address(d.verdictHook.reputation()) == c.reputation, "hook reputation mismatch");
        require(address(d.sensei.kernel()) == address(d.kernel), "sensei kernel mismatch");
        require(address(d.sensei.paymentToken()) == c.paymentToken, "sensei token mismatch");
        require(d.sensei.roninProvider() == c.roninProvider, "ronin provider mismatch");
        require(d.sensei.meshukaEvaluator() == address(d.evaluator), "sensei evaluator mismatch");
        require(d.sensei.jobHook() == address(d.verdictHook), "sensei hook mismatch");
        require(d.sensei.treasury() == c.treasury, "sensei treasury mismatch");
        require(d.sensei.owner() == c.admin, "sensei owner mismatch");
        require(d.sensei.operator() == c.operator, "sensei operator mismatch");
        require(d.sensei.maxBudget() == c.maxBudget, "sensei maxBudget mismatch");

        console2.log("=== ACP deployment ===");
        console2.log("Chain ID:           ", block.chainid);
        console2.log("Deployer (burner):  ", deployer);
        console2.log("Payment Token:      ", c.paymentToken);
        console2.log("Treasury (cold):    ", c.treasury);
        console2.log("Admin (owner):      ", c.admin);
        console2.log("Operator (hot):     ", c.operator);
        console2.log("Server Signer:      ", c.serverSigner);
        console2.log("Ronin Provider:     ", c.roninProvider);
        console2.log("Max Budget (uUSDC): ", c.maxBudget);
        console2.log("Reputation Registry:", c.reputation);
        console2.log("AcpKernel:          ", address(d.kernel));
        console2.log("MeshukaEvaluator:   ", address(d.evaluator));
        console2.log("MeshukaVerdictHook: ", address(d.verdictHook));
        console2.log("SenseiCoordinator:  ", address(d.sensei));
    }

    function _validate(Config memory c, address deployer) internal view {
        require(deployer != address(0), "deployer zero");
        require(c.treasury != address(0), "TREASURY_ADDRESS zero");
        require(c.admin != address(0), "ADMIN_ADDRESS zero");
        require(c.operator != address(0), "OPERATOR_ADDRESS zero");
        require(c.serverSigner != address(0), "SERVER_SIGNER zero");
        require(c.roninProvider != address(0), "RONIN_PROVIDER zero");
        require(c.maxBudget > 0 && c.maxBudget <= MAX_ALLOWED_BUDGET, "MAX_BUDGET out of range");

        // Strict separation of duties; cold-wallet treasury stays receive-only.
        require(c.admin != c.treasury, "ADMIN_ADDRESS is TREASURY_ADDRESS");
        require(c.admin != c.operator, "ADMIN_ADDRESS is OPERATOR_ADDRESS");
        require(c.admin != c.serverSigner, "ADMIN_ADDRESS is SERVER_SIGNER");
        require(c.admin != c.roninProvider, "ADMIN_ADDRESS is RONIN_PROVIDER");
        require(c.admin != deployer, "ADMIN_ADDRESS is the deployer");
        require(c.operator != c.treasury, "OPERATOR_ADDRESS is TREASURY_ADDRESS");
        require(c.operator != c.serverSigner, "OPERATOR_ADDRESS is SERVER_SIGNER");
        require(c.operator != c.roninProvider, "OPERATOR_ADDRESS is RONIN_PROVIDER");
        require(c.operator != deployer, "OPERATOR_ADDRESS is the deployer");
        require(c.serverSigner != c.treasury, "SERVER_SIGNER is TREASURY_ADDRESS");
        require(c.roninProvider != c.treasury, "RONIN_PROVIDER is TREASURY_ADDRESS");
        require(deployer != c.treasury, "deployer is TREASURY_ADDRESS");
        require(c.serverSigner != deployer, "SERVER_SIGNER is the deployer");
        require(c.roninProvider != deployer, "RONIN_PROVIDER is the deployer");
        require(c.serverSigner != c.roninProvider, "SERVER_SIGNER is RONIN_PROVIDER");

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
