# ACP Deployment Package (`acp`)

Unified Foundry deployment and integration package for the three custom ACP AI agents (**Meshuka**, **Ronin**, **Sensei**) plus the production ERC-8183 escrow kernel (`AcpKernel`) on **Base Mainnet (`8453`)**.

## Contracts deployed by `script/DeployAcp.s.sol`

1. `AcpKernel` (`acp/src/AcpKernel.sol`) — hardened ERC-8183 escrow kernel wired to Base Mainnet USDC (`0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913`) with reentrancy protection, CEI ordering, safe ERC-20 transfers, and fee-on-transfer rejection.
2. `MeshukaEvaluator` (`meshuka/src/MeshukaEvaluator.sol`) — EIP-712 server-signed verdict evaluator (Base Mainnet `8453`, Ethereum Mainnet `1`, and Base Sepolia `84532` allowed).
3. `MeshukaVerdictHook` (`meshuka/src/MeshukaVerdictHook.sol`) — `IACPHook` gating `complete` / `reject` on recorded evaluator verdicts.
4. `SenseiCoordinator` (`sensei/src/SenseiCoordinator.sol`) — ERC-8183 epoch job client wired to `AcpKernel`, `MeshukaEvaluator`, `MeshukaVerdictHook`, and Base Mainnet USDC.
5. `IdentityRegistry` (`ronin/src/IdentityRegistry.sol`) — Ronin ERC-8004 identity NFT registry.

## Build and test

Optimizer runs: `7777` (`via_ir = true`, Solc `0.8.28`, `cancun`). Fuzz runs: `50,000`.

```bash
cd acp
forge build
forge test --fuzz-runs 50000
```

## Deploy to Base Mainnet (`8453`)

Set your funded burner/deployer private key in `DEPLOYER_PRIVATE_KEY` (optional: `SERVER_SIGNER`, `RONIN_PROVIDER`, `PAYMENT_TOKEN`, `BASESCAN_API_KEY`). By default, `SERVER_SIGNER` and `RONIN_PROVIDER` initialize to the deployer EOA (both can be rotated later by `owner`), and `PAYMENT_TOKEN` defaults to Base Mainnet USDC (`0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913`).

Dry-run simulation:

```bash
cd acp
export DEPLOYER_PRIVATE_KEY=0x...
forge script script/DeployAcp.s.sol:DeployAcp --rpc-url https://mainnet.base.org -vv
```

Live broadcast to Base Mainnet (`8453`):

```bash
cd acp
export DEPLOYER_PRIVATE_KEY=0x...
forge script script/DeployAcp.s.sol:DeployAcp \
  --rpc-url https://mainnet.base.org \
  --broadcast -vv
```

Live broadcast + Basescan verification:

```bash
cd acp
export DEPLOYER_PRIVATE_KEY=0x...
export BASESCAN_API_KEY=...
forge script script/DeployAcp.s.sol:DeployAcp \
  --rpc-url https://mainnet.base.org \
  --broadcast \
  --verify \
  --etherscan-api-key "$BASESCAN_API_KEY" -vv
```
