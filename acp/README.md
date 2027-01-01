# ACP Deployment Package (`acp`)

Unified Foundry deployment and integration package for the three custom ACP AI agents (**Meshuka**, **Ronin**, **Sensei**) plus the production ERC-8183 escrow kernel (`AcpKernel`) on **Base Mainnet (`8453`)**.

## Contracts deployed by `script/DeployAcp.s.sol`

1. `AcpKernel` (`acp/src/AcpKernel.sol`) — hardened ERC-8183 escrow kernel wired to Base Mainnet USDC (`0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913`) with reentrancy protection, CEI ordering, OpenZeppelin `SafeERC20`/`ReentrancyGuard`, fee-on-transfer rejection, ERC-3009 `fundWithAuthorization`, and a 24-hour `REVIEW_GRACE_PERIOD` for submitted jobs.
2. `MeshukaEvaluator` (`meshuka/src/MeshukaEvaluator.sol`) — EIP-712 / ERC-5267 server-signed verdict evaluator (EOA or ERC-1271 Safe) bound to `allowedClient`, `job.provider`, per-player and global (`1,000 USDC/day`) daily payout caps, and Base Mainnet (`8453`), Ethereum Mainnet (`1`), Base Sepolia (`84532`), and local Foundry (`31337`).
3. `MeshukaVerdictHook` (`meshuka/src/MeshukaVerdictHook.sol`) — `IACPHook` enforcing `SenseiCoordinator.expectedDeliverable`, gating `complete` / `reject` on recorded evaluator verdicts, and publishing ERC-8004 reputation outcomes.
4. `SenseiCoordinator` (`sensei/src/SenseiCoordinator.sol`) — ERC-8183 epoch job client with separated `operator` (hot job execution within `maxBudget` and `MAX_JOB_DURATION = 7 days`), `owner` (`ADMIN_ADDRESS`, `Ownable2Step` from block 0, `renounceOwnership()` disabled), and immutable receive-only cold-wallet `treasury` (`withdrawToTreasury(uint256)`). Holds a bounded operating float and resets kernel allowance to `0` on every `fundEpochJob`.

Ronin's `IdentityRegistry` is not deployed. Agents live in the shared ERC-8004 registry on Base (`0x8004A169FB4a3325136EB29fA0ceB6D2e539a432`), and outcomes go to its reputation registry (`0x8004BAa17C55a88189AE136b182e5fdA19dE9b63`).

## Custody model

- **`TREASURY_ADDRESS` (cold wallet, receive-only):** Immutable refund destination on `SenseiCoordinator`. Put only its public address in env; never put its seed phrase or private key in deploy scripts, servers, or CI. Before mainnet deploy, verify the address on your hardware wallet screen and test a round-trip (`1 USDC` + Base ETH in, then spend back out).
- **`ADMIN_ADDRESS` (owner):** Strictly distinct from `TREASURY_ADDRESS` and the deployer. Owns `MeshukaEvaluator` and `SenseiCoordinator` from block 0 (`Ownable2Step`), authorizes `withdrawToTreasury(amount)`, rotates `operator` / `serverSigner` / `roninProvider` / `maxBudget`, and links the ERC-8004 agent on `MeshukaVerdictHook`.
- **`OPERATOR_ADDRESS` (hot key):** Runs routine `openEpochJob` / `fundEpochJob` / `rejectOpenEpochJob` within `maxBudget`. Cannot withdraw funds or change admin settings.

## Funding with a signature

A client can fund a job without an approval by signing USDC's ERC-3009 `ReceiveWithAuthorization`: `from` is the client, `to` is the kernel, `value` is the budget, and `nonce` is `kernel.authorizationNonce(jobId, budget, optParams)`. Anyone can then send it with `fundWithAuthorization`, so the client needs no gas. The nonce ties the signature to that one job.

This does not work for jobs judged by the deployed `MeshukaEvaluator`: it only judges jobs opened by `SenseiCoordinator` (`allowedClient`), and Sensei cannot sign. Use it with another evaluator.

## Things to know

- **Do not fund a job that names this `MeshukaEvaluator` unless you are Sensei.** The kernel accepts the money, but the evaluator can neither complete nor reject the job, so the budget stays locked until the job expires.
- **Job budgets must be whole Silver.** `fundEpochJob` refuses any amount that is not a multiple of `5000` micro-USDC (`BudgetNotWholeSilver`), because Meshuka could never approve it for payout.
- **Refunds can come later than ERC-8183 describes.** A submitted job always gets 24 hours of review from submission, so `claimRefund` may open up to 24 hours after `expiredAt`. Read `evaluationDeadline(jobId)` for the exact time.
- **Finished work can go unpaid when a daily cap is used up.** The verdict has to wait for the next UTC day, and a job submitted just after midnight may reach its refund deadline seconds after the cap resets. Six epochs on three chains is 18 jobs a day, so what fits depends on the player the server names in each verdict:
  - **Same player on every job:** they share that player's 100 USDC a day, so keep `MAX_BUDGET` at `5555000` (5.555 USDC) or less.
  - **A different player on every job:** only the 1,000 USDC daily cap applies, so `55000000` (55 USDC) or less fits.

## Build and test

Optimizer runs: `50000` (`via_ir = true`, Solc `0.8.39`, `cancun`). Fuzz runs: `50,500`.

```bash
cd acp
forge build --no-lint --sizes
forge test --fuzz-runs 50500
```

Live Base Mainnet (`8453`) fork release-gate test (against real Base USDC and Base ERC-8004 Reputation Registry):

```bash
cd acp
BASE_RPC_URL=https://mainnet.base.org forge test --match-contract AcpBaseForkReleaseGateTest -vv
```

## Deploy to Base Mainnet (`8453`)

| Variable | Needed | What it is |
|---|---|---|
| `TREASURY_ADDRESS` | yes | Immutable receive-only non-custodial cold wallet public address (no key here) |
| `ADMIN_ADDRESS` | yes | Separate admin address owning `MeshukaEvaluator` and `SenseiCoordinator` (`Ownable2Step`) |
| `OPERATOR_ADDRESS` | yes | Hot server operator key for routine `SenseiCoordinator` job execution |
| `SERVER_SIGNER` | yes | Signs Meshuka's verdicts (a key or an ERC-1271 contract such as a Safe) |
| `RONIN_PROVIDER` | yes | Submits records and receives payment |
| `MAX_BUDGET` | yes | Per-job USDC cap in micro-USDC (`1` .. `100000000`, e.g. `5555000` = 5.555 USDC). Keep it at `5555000` or less if every job names the same player, see "Things to know" |
| `DEPLOYER_PRIVATE_KEY` | optional | Omit when using `--account deployer` (encrypted keystore) or `--ledger` |
| `PAYMENT_TOKEN` | other networks only | Always USDC on Base (`0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913`) and Base Sepolia |
| `REPUTATION_REGISTRY` | other networks only | Defaults to the shared ERC-8004 registry on Base and Base Sepolia (`address(0)` disables reputation) |

The five role addresses and the deployer must be six different addresses, or the script aborts before broadcasting.

### Recommended: Encrypted Foundry keystore (`--account deployer`)

Create a new burner wallet locally (encrypted at rest, never stored in plaintext env), or import a key you already have:

```bash
mkdir -p ~/.foundry/keystores
cast wallet new ~/.foundry/keystores deployer   # new wallet
cast wallet import deployer --interactive       # or: existing key
```

The wallet needs some ETH on the target network, even for a dry run.

### Try it on Base Sepolia (`84532`) first

Set the same variables as below, with test-only wallets. The script fills in the test USDC and the shared registries. Leave out `--broadcast` for a dry run.

```bash
cd acp
forge script script/DeployAcp.s.sol:DeployAcp \
  --rpc-url https://sepolia.base.org \
  --account deployer \
  --broadcast -vv
```

| Base Sepolia | Address |
|---|---|
| USDC (test) | `0x036CbD53842c5426634e7929541eC2318f3dCF7e` |
| ERC-8004 reputation registry | `0x8004B663056A597Dffe9eCcC1965A193B7388713` |
| ERC-8004 identity registry | `0x8004A818BFB912233c491871b3d84c89A494BD9e` |

You also need test USDC from Circle's faucet, and a Ronin agent registered in the Sepolia identity registry.

### Base Mainnet

Dry-run simulation:

```bash
cd acp
export TREASURY_ADDRESS=0x... ADMIN_ADDRESS=0x... OPERATOR_ADDRESS=0x... \
       SERVER_SIGNER=0x... RONIN_PROVIDER=0x... MAX_BUDGET=5555000
forge script script/DeployAcp.s.sol:DeployAcp \
  --rpc-url https://mainnet.base.org \
  --account deployer -vv
```

Live broadcast to Base Mainnet (`8453`):

```bash
cd acp
export TREASURY_ADDRESS=0x... ADMIN_ADDRESS=0x... OPERATOR_ADDRESS=0x... \
       SERVER_SIGNER=0x... RONIN_PROVIDER=0x... MAX_BUDGET=5555000
forge script script/DeployAcp.s.sol:DeployAcp \
  --rpc-url https://mainnet.base.org \
  --account deployer \
  --broadcast -vv
```

Live broadcast + Basescan verification:

```bash
cd acp
export TREASURY_ADDRESS=0x... ADMIN_ADDRESS=0x... OPERATOR_ADDRESS=0x... \
       SERVER_SIGNER=0x... RONIN_PROVIDER=0x... MAX_BUDGET=5555000
export BASESCAN_API_KEY=...
forge script script/DeployAcp.s.sol:DeployAcp \
  --rpc-url https://mainnet.base.org \
  --account deployer \
  --broadcast \
  --verify \
  --etherscan-api-key "$BASESCAN_API_KEY" -vv
```

## After deploying

1. Verify `evaluator.owner() == ADMIN_ADDRESS`, `sensei.owner() == ADMIN_ADDRESS`, and `sensei.treasury() == TREASURY_ADDRESS` (ownership is already on `ADMIN_ADDRESS` from block 0; the burner deployer holds zero post-deploy roles).
2. From `ADMIN_ADDRESS`, call `setAgent(roninProvider, agentId)` on `MeshukaVerdictHook` to enable ERC-8004 reputation for Ronin's agent.
3. Transfer a bounded operating float of Base USDC directly to `SenseiCoordinator` (no standing treasury allowance).
