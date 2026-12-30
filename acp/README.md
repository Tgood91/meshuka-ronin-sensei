# ACP Deployment Package (`acp`)

Unified Foundry deployment and integration package for the three custom ACP AI agents (**Meshuka**, **Ronin**, **Sensei**) plus the production ERC-8183 escrow kernel (`AcpKernel`) on **Base Mainnet (`8453`)**.

## Contracts deployed by `script/DeployAcp.s.sol`

1. `AcpKernel` (`acp/src/AcpKernel.sol`) — hardened ERC-8183 escrow kernel wired to Base Mainnet USDC (`0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913`) with reentrancy protection, CEI ordering, safe ERC-20 transfers, and fee-on-transfer rejection.
2. `MeshukaEvaluator` (`meshuka/src/MeshukaEvaluator.sol`) — EIP-712 server-signed verdict evaluator (Base Mainnet `8453`, Ethereum Mainnet `1`, and Base Sepolia `84532` only).
3. `MeshukaVerdictHook` (`meshuka/src/MeshukaVerdictHook.sol`) — `IACPHook` gating `complete` / `reject` on recorded evaluator verdicts.
4. `SenseiCoordinator` (`sensei/src/SenseiCoordinator.sol`) — ERC-8183 epoch job client wired to `AcpKernel`, `MeshukaEvaluator`, `MeshukaVerdictHook`, and Base Mainnet USDC.

Ronin's `IdentityRegistry` is not deployed. Agents live in the shared ERC-8004 registry on Base (`0x8004A169FB4a3325136EB29fA0ceB6D2e539a432`), and outcomes go to its reputation registry (`0x8004BAa17C55a88189AE136b182e5fdA19dE9b63`).

## Funding with a signature

A client can fund a job without an approval by signing USDC's ERC-3009 `ReceiveWithAuthorization`: `from` is the client, `to` is the kernel, `value` is the budget, and `nonce` is `kernel.authorizationNonce(jobId, budget, optParams)`. Anyone can then send it with `fundWithAuthorization`, so the client needs no gas. The nonce ties the signature to that one job.

## Build and test

Optimizer runs: `7777` (`via_ir = true`, Solc `0.8.39`, `cancun`). Fuzz runs: `50,000`.

```bash
cd acp
forge build
forge test --fuzz-runs 50000
```

## Try it on Base Sepolia (`84532`) first

The script fills in the test USDC and the shared ERC-8004 registries, so only the role variables below are needed. Leave out `--broadcast` for a dry run.

```bash
cd acp
export DEPLOYER_PRIVATE_KEY=0x... SERVER_SIGNER=0x... RONIN_PROVIDER=0x... ACP_OWNER=0x...
forge script script/DeployAcp.s.sol:DeployAcp --rpc-url https://sepolia.base.org --broadcast -vv
```

| Base Sepolia | Address |
|---|---|
| USDC (test) | `0x036CbD53842c5426634e7929541eC2318f3dCF7e` |
| ERC-8004 reputation registry | `0x8004B663056A597Dffe9eCcC1965A193B7388713` |
| ERC-8004 identity registry | `0x8004A818BFB912233c491871b3d84c89A494BD9e` |

You need Base Sepolia ETH in the burner, test USDC from Circle's faucet, and a Ronin agent registered in the Sepolia identity registry. Use test-only keys.

## Deploy to Base Mainnet (`8453`)

| Variable | Needed | What it is |
|---|---|---|
| `DEPLOYER_PRIVATE_KEY` | yes | Funded burner key, used only to deploy |
| `SERVER_SIGNER` | yes | Signs Meshuka's verdicts (a key or an ERC-1271 contract) |
| `RONIN_PROVIDER` | yes | Submits records and receives payment |
| `ACP_OWNER` | yes | Final owner of the evaluator and Sensei. Use a Safe |
| `PAYMENT_TOKEN` | other networks only | Defaults to USDC on Base and Base Sepolia |
| `REPUTATION_REGISTRY` | other networks only | Defaults to the shared registry on Base and Base Sepolia. The zero address turns reputation off |

The deployer, signer, provider and owner must be four different addresses, or the script stops.

Dry-run simulation:

```bash
cd acp
export DEPLOYER_PRIVATE_KEY=0x... SERVER_SIGNER=0x... RONIN_PROVIDER=0x... ACP_OWNER=0x...
forge script script/DeployAcp.s.sol:DeployAcp --rpc-url https://mainnet.base.org -vv
```

Live broadcast to Base Mainnet (`8453`):

```bash
cd acp
export DEPLOYER_PRIVATE_KEY=0x... SERVER_SIGNER=0x... RONIN_PROVIDER=0x... ACP_OWNER=0x...
forge script script/DeployAcp.s.sol:DeployAcp \
  --rpc-url https://mainnet.base.org \
  --broadcast -vv
```

Live broadcast + Basescan verification:

```bash
cd acp
export DEPLOYER_PRIVATE_KEY=0x... SERVER_SIGNER=0x... RONIN_PROVIDER=0x... ACP_OWNER=0x...
export BASESCAN_API_KEY=...
forge script script/DeployAcp.s.sol:DeployAcp \
  --rpc-url https://mainnet.base.org \
  --broadcast \
  --verify \
  --etherscan-api-key "$BASESCAN_API_KEY" -vv
```

## After deploying

1. From `ACP_OWNER`, call `acceptOwnership()` on `MeshukaEvaluator` and on `SenseiCoordinator`. Until then the burner key still owns both.
2. From `ACP_OWNER`, call `setAgent(roninProvider, agentId)` on `MeshukaVerdictHook` to turn on reputation for Ronin's agent.
3. Send USDC to `SenseiCoordinator` before funding jobs.
