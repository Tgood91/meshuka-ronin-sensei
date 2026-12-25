# Meshuka, Ronin, and Sensei

This repository holds the three agents and the ERC-8183 jobs that connect them.

- `meshuka/` is the ACP / ERC-8183 evaluator and verdict hook. Meshuka is the only role that completes or rejects a submitted job.
- `ronin/` is the separate ERC-8004 identity NFT and the dry-run stablecoin cron flows. Ronin is the provider of the epoch record.
- `sensei/` is the ACP / ERC-8183 client. After a Ronin epoch, Sensei opens the job whose deliverable is that epoch record.

Each of those folders, and this root, has a `.dockerignore` so build output, git metadata, secrets, and zip archives stay out of a Docker build context.

Nothing in this repository has been deployed, signed, or swapped. The job kernel used by the tests is the local mock in `meshuka/src/mocks/MockERC8183.sol`, copied into `sensei/test/mocks/` for Sensei's tests. It is not a production escrow.

## Roles on a job

ERC-8183, the job standard behind ACP, has three roles:

| Role | Who | What that role does |
|---|---|---|
| Client | Sensei | Opens the job, sets the budget, funds it, and may reject it only while it is still Open. |
| Provider | Ronin | Submits the epoch-record hash as the job deliverable. |
| Evaluator | Meshuka | Completes or rejects the job after it has been submitted. |

Sensei is the client because Sensei is the caller of `createJob`. The kernel records `msg.sender` as the client. The owner of the Sensei contract decides when to open and fund a job. That owner is not the job client.

Sensei has no function that calls `complete`. `rejectOpenEpochJob` reverts with `NotOpen` once the job is Funded or Submitted. After that point only the evaluator may reject, and only the evaluator may complete.

Sensei is not an ERC-8004 identity NFT. Meshuka stays ACP-only. Ronin's identity NFT stays separate from this job flow.

## What an epoch job records

Ronin plans stablecoin epochs every four hours, six epochs in a UTC day. The cron is `0 */4 * * *`.

| Epoch | UTC | America/Regina (UTC-6) |
|---|---|---|
| 1 | 00:00 | 18:00 previous day |
| 2 | 04:00 | 22:00 previous day |
| 3 | 08:00 | 02:00 |
| 4 | 12:00 | 06:00 |
| 5 | 16:00 | 10:00 |
| 6 | 20:00 | 14:00 |

A job is for one epoch on one chain. Sensei accepts these chain ids as the chain the epoch record describes, not as the chain the kernel itself runs on:

| Chain | Chain id |
|---|---|
| Base | 8453 |
| Monad | 143 |
| BNB Chain | 56 |

The record hash must be nonzero. The Base plan size recorded on Sensei is 10 cents. Swaps and broadcasts stay disabled: `SWAPS_ENABLED` and `BROADCAST_ENABLED` are both false. Opening a job does not swap, sign, or broadcast anything.

For each job it opens, Sensei stores:

- the kernel job id
- the epoch, from 1 through 6
- the chain id
- the expected epoch-record hash
- the Ronin provider and Meshuka evaluator that were configured when the job was opened
- the owner address that requested the job
- the time the job was opened

The job description written onto the kernel names the epoch, the chain, and the record hash.

## Job statuses

The local kernel uses these statuses, in this order:

| Status | Meaning for a Sensei epoch job |
|---|---|
| Open | Sensei created the job. It is not funded yet. Sensei may still reject it. |
| Funded | Sensei set the budget and funded the escrow. Ronin may submit. Sensei may not reject it. |
| Submitted | Ronin submitted a deliverable. Meshuka may complete or reject it. Sensei may not do either. |
| Completed | The evaluator completed the submitted job. The mock kernel pays the budget to the provider. |
| Rejected | The job was rejected. An Open job can be rejected by the client. A Funded or Submitted job can be rejected by the evaluator. A funded rejection refunds the client on the mock kernel. |
| Expired | The job passed its expiry while Funded or Submitted, and the client claimed the refund. `claimRefund` is not hookable. |

## Job flow

1. Configure the roles. The owner sets the kernel, the Ronin provider, and the Meshuka evaluator, either in the Sensei constructor or later with `setKernel`, `setRoninProvider`, and `setMeshukaEvaluator`. `setJobHook` can attach an optional ERC-8183 hook, such as Meshuka's verdict hook. `setPaymentToken` sets the escrow token. Only the mock USDC is used, and only in tests.

2. Open the job. The owner calls `openEpochJob(epoch, chainId, recordHash)`. The default expiry is one day after the call. `openEpochJob(epoch, chainId, recordHash, expiredAt)` sets an explicit expiry. Sensei calls `createJob(ronin, meshuka, expiredAt, description, hook)`. The new job starts Open, with Sensei as client, Ronin as provider, and Meshuka as evaluator.

3. Fund the job. The owner calls `fundEpochJob(jobId, budget)`. Sensei, as the client, calls `setBudget` and then `fund`. The escrow token is pulled from Sensei, so Sensei must already hold the budget and must have a payment token set. The budget must be nonzero. Funding moves the job from Open to Funded.

4. Submit the record. Ronin, and only the provider, calls `submit(jobId, deliverable, "")` on the kernel. That moves the job from Funded to Submitted. `deliverableMatches(jobId)` is true when the submitted deliverable equals the record hash Sensei stored. A mismatch is only reported. Sensei does not reject the job for a mismatch. The job stays Submitted so Meshuka can judge it.

5. Judge the job. Meshuka completes or rejects the submitted job. On the mock kernel, completion pays the provider, and an evaluator rejection of a funded or submitted job refunds the client.

Sensei can cancel a job that is still Open by calling `rejectOpenEpochJob(jobId, reason)`. That is the client's reject, and it is refused after funding.

## Checks before a job opens

`openEpochJob` reverts when:

- the caller is not the owner (`NotOwner`)
- the kernel is unset (`KernelUnset`)
- the Ronin provider is unset (`ProviderUnset`)
- the Meshuka evaluator is unset (`EvaluatorUnset`)
- the epoch is 0 or greater than 6 (`BadEpoch`)
- the chain is not Base 8453, Monad 143, or BNB Chain 56 (`BadChain`)
- the record hash is zero (`EmptyRecord`)
- the same epoch, chain, and record hash already has a job (`DuplicateRecord`)

The duplicate key is `keccak256(abi.encode(epoch, chainId, recordHash))`, exposed as `recordKey`. A different record hash for the same epoch and chain is allowed. The duplicate slot stays taken even if that Open job is later rejected.

`fundEpochJob` reverts when the job id is not one Sensei opened (`UnknownJob`), the payment token is unset (`PaymentTokenUnset`), or the budget is zero (`ZeroBudget`).

## Reading a job

- `getEpochJob(jobId)` returns the epoch, chain, record hash, provider, evaluator, requester, and open time that Sensei stored.
- `jobStatus(jobId)` returns the current kernel status.
- `deliverableMatches(jobId)` compares the kernel deliverable with the stored record hash.
- `jobForRecord(recordKey)` returns the job id opened for that epoch, chain, and record hash, or 0.

## Tests

From each project folder:

```
forge test
```

Sensei's suite has 21 tests. They cover job creation with the three roles, funding, Ronin submitting the record, a mismatched deliverable, provider-only submission, Sensei's inability to complete or reject a submitted or funded job, rejection while Open, evaluator completion and rejection, bad epoch, bad chain, empty record, unset roles, duplicates, owner-only calls, funding checks, and unknown jobs.

Meshuka has 30 tests. Ronin has 36 tests. Those projects were not changed by the Sensei client work.
