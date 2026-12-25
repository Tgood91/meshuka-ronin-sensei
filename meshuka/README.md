# Meshuka ERC-8183 evaluator and verdict hook

Local Foundry project for Stampede City, YYC Edition (Calgary GTA).

This is a local implementation. The ERC-XXXX v2 package said to be attached to an earlier Meshuka build was not present in this workspace, and no Meshuka or ERC-8183 repository was found among Tgood91's public GitHub repositories. These contracts do not reproduce that missing package.

This project is ACP / ERC-8183 only. It does not implement ERC-8004 and does not contain an identity NFT or identity registry.

Nothing here has been deployed or broadcast. Intended network is Base Sepolia (chain id 84532). Base mainnet (8453) and Ethereum mainnet (1) are refused by the evaluator.

## Contracts

- `src/MeshukaEvaluator.sol` — ERC-8183 evaluator. It verifies a server-signed EIP-712 verdict and is the address that calls `complete` or `reject`.
- `src/MeshukaVerdictHook.sol` — verdict hook implementing `IACPHook` (`beforeAction` / `afterAction`) from the public ERC-8183 spec. The erc-8183/base-contracts docs name the same two functions `IERC8183Hook`.
- `src/interfaces/IACPHook.sol` — spec hook interface.
- `src/interfaces/IERC8183.sol` — minimal job interface.
- `src/mocks/MockERC8183.sol` — local kernel used only for tests.
- `src/mocks/MockUSDC.sol` — local escrow token used only for tests.

## Verdict checks

- Server signer must sign the verdict. A client signature is rejected.
- Nonce and idempotency key are single-use.
- Peg is 1 Silver = 5000 micro-USDC. The golden_cases.lua value of 1000 is rejected.
- `microUsdcAmount` must equal `silverAmount * 5000`.
- Fee must be at most 500 bps.
- Real-world cash-out is capped at 20,000 Silver per player per UTC day.
- Broker channel cannot use real-world settlement.
- Signed chain id must match the current chain.

A bad signature, replay, expiry, deliverable mismatch, or mainnet chain reverts and leaves the job unchanged. A valid signature that fails a policy rule causes the evaluator to reject the job.

The hook blocks `complete` unless the evaluator recorded a completion verdict, and blocks evaluator `reject` unless it recorded a rejection. The client may still reject an Open job. `claimRefund` is not hookable.

## Build

```
forge build
forge test --fuzz-runs 50000
```

Optimizer runs: 7101. `via_ir` is enabled because the verdict hash otherwise hits stack-too-deep.
