# Sensei ACP client

Sensei is the ACP / ERC-8183 client that joins Ronin and Meshuka.

- **Sensei** is the client. After each Ronin epoch, Sensei opens a job on the ERC-8183 kernel whose deliverable is that epoch record. On that job the client is Sensei, the provider is Ronin, and the evaluator is Meshuka.
- **Ronin** is the provider of the epoch record. Ronin submits the record hash as the job deliverable on the kernel.
- **Meshuka** is the evaluator. Meshuka is the only role that completes or rejects a submitted job. Meshuka stays ACP-only.

Sensei is not an ERC-8004 identity NFT. Swaps and broadcasts stay disabled.

## Job flow

1. The owner configures the kernel, the Ronin provider, and the Meshuka evaluator (`setKernel`, `setRoninProvider`, `setMeshukaEvaluator`), or passes them to the constructor.
2. The owner calls `openEpochJob(epoch, chainId, recordHash)`. Sensei calls `createJob(ronin, meshuka, expiredAt, description, hook)` on the kernel, so the kernel records Sensei as the client. Sensei stores the expected epoch, chain id, and record hash for that job id.
3. The operator calls `fundEpochJob(jobId, budget)`. Sensei, as the client, sets the budget and funds the job. The escrow token is pulled from Sensei. The budget must be a multiple of 5,000 micro-USDC (1 Silver) and at most `maxBudget`.
4. Ronin calls `submit(jobId, deliverable, "")` on the kernel. `deliverableMatches(jobId)` reports whether the submitted deliverable equals the record hash Sensei stored. Meshuka's verdict hook reads `expectedDeliverable(jobId)` and refuses any other record.
5. Meshuka completes or rejects the submitted job. Sensei has no function that calls `complete`. `rejectOpenEpochJob` lets Sensei, as the client, reject a job only while it is still Open, which matches the kernel rule. Once a job is Funded or Submitted it reverts with `NotOpen`.

## Constraints

- Epochs are 1 through 6.
- Chains are Base (8453), Monad (143), and BNB Chain (56). These are the chains the epoch record describes, not the chain the kernel runs on.
- The record hash must be nonzero.
- The kernel, the Ronin provider, and the Meshuka evaluator must all be set before a job can be opened.
- The same epoch, chain, and record hash can have one live or completed job (`DuplicateRecord`). It can be opened again after a reject or expiry.
- The kernel is fixed once the first job is opened (`KernelLocked`).
- Refunds return to this contract. The owner takes them out with `withdraw(token, to, amount)`.
- Ownership is two-step and cannot be renounced.
- A different record hash for the same epoch and chain is allowed.
- Only the owner opens, funds, or rejects jobs, or changes the configuration.
- The Base plan size recorded here is 10 cents.

The earlier off-kernel review record (request, submit, close) is replaced by this job flow. The kernel job is now the review.

## Files

- `src/SenseiCoordinator.sol`: the Sensei ACP client.
- `src/interfaces/IERC8183Client.sol`: the kernel calls Sensei uses.
- `test/mocks/`: copies of Meshuka's `MockERC8183`, `MockUSDC`, `IACPHook`, and `IERC8183`, used only by the tests. The only change is the import path in `MockERC8183`. Meshuka's own files are unchanged.
- `test/SenseiCoordinator.t.sol`: Foundry tests for the job flow.
- `test/SenseiFuzz.t.sol`: fuzz tests for job input, budgets, withdrawals, roles, and reopening records, plus an invariant test that every USDC is accounted for.

The owner can change `maxBudget`, the cap for one job, but never above `MAX_ALLOWED_BUDGET` (100 USDC).

## Build

```
forge build
forge test --fuzz-runs 50000
```

Optimizer runs: 7777. Fuzz runs: 50,000.

Nothing here has been deployed, signed, or swapped.

The detailed job write-up, including statuses, checks, and the epoch schedule, is in the repository root `README.md`.
