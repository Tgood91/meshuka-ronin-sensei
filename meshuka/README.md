# Meshuka ERC-8183 evaluator and verdict hook

Local Foundry project for Stampede City, YYC Edition (Calgary GTA).

This is a local implementation. The ERC-XXXX v2 package said to be attached to an earlier Meshuka build was not present in this workspace, and no Meshuka or ERC-8183 repository was found among Tgood91's public GitHub repositories. These contracts do not reproduce that missing package.

This project does not contain an identity NFT or identity registry. The verdict hook can write job outcomes to the shared ERC-8004 reputation registry.

Nothing here has been deployed or broadcast. The evaluator works only on Base (8453), Base Sepolia (84532), Ethereum (1), and a local Foundry chain (31337). Any other chain reverts with `UnsupportedChain`.

## Contracts

- `src/MeshukaEvaluator.sol` — ERC-8183 evaluator. It verifies a server-signed EIP-712 verdict and is the address that calls `complete` or `reject`.
- `src/MeshukaVerdictHook.sol` — verdict hook implementing `IACPHook` (`beforeAction` / `afterAction`) from the public ERC-8183 spec. The erc-8183/base-contracts docs name the same two functions `IERC8183Hook`.
- `src/interfaces/IACPHook.sol` — spec hook interface.
- `src/interfaces/IERC8183.sol` — minimal job interface.
- `src/mocks/MockERC8183.sol` — local kernel used only for tests.
- `src/mocks/MockUSDC.sol` — local escrow token used only for tests.

## Verdict checks

- Server signer must sign the verdict. It can be a key or an ERC-1271 contract such as a Safe. A client signature is rejected.
- Nonce and idempotency key are single-use.
- Peg is 1 Silver = 5000 micro-USDC. The golden_cases.lua value of 1000 is rejected.
- `microUsdcAmount` must equal `silverAmount * 5000`, and must equal the job's escrowed budget (`AmountMismatch`).
- Fee must be at most 500 bps. It is only checked; no fee is taken from the escrow.
- A signed complete must name a player, and payouts are capped at 20,000 Silver (100 USDC) per player per UTC day. In-game and real-world settlements share that cap, because both pay USDC from the escrow.
- Broker channel cannot use real-world settlement.
- Signed chain id must match the current chain.
- The signing domain is readable through ERC-5267 (`eip712Domain`). It is still `MeshukaVerdict`, version `1`.

A signed complete either pays or reverts. Only a signed reject rejects a job. A revert leaves the job and the nonce unused, so the same verdict can be sent again, for example the day after a player hits the daily cap. It must still arrive before the job's refund deadline (`evaluationDeadline` on the kernel), or the job can be refunded instead of paid.

Only jobs opened by `allowedClient` are judged. The deployer can set it once; after that only the owner can change it. Zero allows any client.

The hook blocks `complete` unless the evaluator recorded a completion verdict, and blocks evaluator `reject` unless it recorded a rejection. The client may still reject an Open job. `claimRefund` is not hookable.

On jobs opened by the configured `recordClient` (Sensei), the hook also blocks `submit` unless the deliverable is the record that client expects.

## Reputation

When a submitted job is completed or rejected, the hook gives the provider's ERC-8004 agent feedback: `1` for completed, `0` for rejected, `tag1` `acp-job`. The evaluator's owner links a provider to its agent with `setAgent(provider, agentId)`; the provider must own the agent or be its verified wallet. If the registry call fails, payment still goes through and anyone can call `recordOutcome(jobId)` later.

Ownership of the evaluator is two-step and cannot be renounced.

## Build

```
forge build
forge test --fuzz-runs 50000
```

Optimizer runs: 7777. `via_ir` is enabled because the verdict hash otherwise hits stack-too-deep.
