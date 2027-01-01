# Meshuka, Ronin, and Sensei

This repository holds the three agents and the ERC-8183 jobs that connect them.

- `meshuka/` is the ACP / ERC-8183 evaluator and verdict hook. Meshuka is the only role that completes or rejects a submitted job.
- `ronin/` is the separate ERC-8004 identity NFT and the dry-run stablecoin cron flows. Ronin is the provider of the epoch record.
- `sensei/` is the ACP / ERC-8183 client. After a Ronin epoch, Sensei opens the job whose deliverable is that epoch record.

Each of those folders, and this root, has a `.dockerignore` so build output, git metadata, secrets, and zip archives stay out of a Docker build context.

Nothing in this repository has been deployed, signed, or swapped. The job kernel used by the tests is the local mock in `meshuka/src/mocks/MockERC8183.sol`, copied into `sensei/test/mocks/` for Sensei's tests. It is not a production escrow. The production kernel is `acp/src/AcpKernel.sol`.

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

1. Configure the roles. The owner sets the kernel, the Ronin provider, and the Meshuka evaluator, either in the Sensei constructor or later with `setKernel`, `setRoninProvider`, and `setMeshukaEvaluator`. `setJobHook` can attach an optional ERC-8183 hook, such as Meshuka's verdict hook. `setPaymentToken` sets the escrow token. `setKernel` stops working once the first job is opened, because job ids belong to one kernel.

2. Open the job. The owner calls `openEpochJob(epoch, chainId, recordHash)`. The default expiry is one day after the call. `openEpochJob(epoch, chainId, recordHash, expiredAt)` sets an explicit expiry. Sensei calls `createJob(ronin, meshuka, expiredAt, description, hook)`. The new job starts Open, with Sensei as client, Ronin as provider, and Meshuka as evaluator.

3. Fund the job. The operator calls `fundEpochJob(jobId, budget)`. Sensei, as the client, calls `setBudget` and then `fund`. The escrow token is pulled from Sensei, so Sensei must already hold the budget. The budget must be a multiple of 5,000 micro-USDC (1 Silver), because Meshuka pays whole Silver only, and at most `maxBudget`. Funding moves the job from Open to Funded.

4. Submit the record. Ronin, and only the provider, calls `submit(jobId, deliverable, "")` on the kernel. That moves the job from Funded to Submitted. `deliverableMatches(jobId)` is true when the submitted deliverable equals the record hash Sensei stored. With Meshuka's verdict hook attached, a wrong record cannot be submitted at all: the call reverts with `WrongRecord` and Ronin can send the right one. Without the hook a mismatch is only reported.

5. Judge the job. Meshuka completes or rejects the submitted job. On the mock kernel, completion pays the provider, and an evaluator rejection of a funded or submitted job refunds the client.

Sensei can cancel a job that is still Open by calling `rejectOpenEpochJob(jobId, reason)`. That is the client's reject, and it is refused after funding.

Refunds from rejected and expired jobs return to the Sensei contract. The owner takes them out with `withdraw(token, to, amount)`.

## Checks before a job opens

`openEpochJob` reverts when:

- the caller is not the owner (`OwnableUnauthorizedAccount`)
- the kernel is unset (`KernelUnset`)
- the Ronin provider is unset (`ProviderUnset`)
- the Meshuka evaluator is unset (`EvaluatorUnset`)
- the epoch is 0 or greater than 6 (`BadEpoch`)
- the chain is not Base 8453, Monad 143, or BNB Chain 56 (`BadChain`)
- the record hash is zero (`EmptyRecord`)
- the same epoch, chain, and record hash already has a live or completed job (`DuplicateRecord`)

The duplicate key is `keccak256(abi.encode(epoch, chainId, recordHash))`, exposed as `recordKey`. A different record hash for the same epoch and chain is allowed. The same record can be opened again after its job was rejected or expired.

`fundEpochJob` reverts when the job id is not one Sensei opened (`UnknownJob`), the budget is zero (`ZeroBudget`), above the cap (`ExceedsMaxBudget`) or not a multiple of 5,000 micro-USDC (`BudgetNotWholeSilver`), or the job was opened for a provider that has since been replaced (`RetiredProvider`).

## Reading a job

- `getEpochJob(jobId)` returns the epoch, chain, record hash, provider, evaluator, requester, and open time that Sensei stored.
- `jobStatus(jobId)` returns the current kernel status.
- `expectedDeliverable(jobId)` returns the record hash Ronin must submit.
- `deliverableMatches(jobId)` compares the kernel deliverable with the stored record hash.
- `jobForRecord(recordKey)` returns the job id opened for that epoch, chain, and record hash, or 0.


## Ronin cron tokens and swap resources

Ronin is the agent that plans the stablecoin swaps. Meshuka does not swap, and Sensei does not swap. The cron flows are dry-run only: `swapsEnabled`, `broadcast`, and `deploy` are false. Nothing here submits a swap.

The schedule is every four hours, six epochs a day, cron `0 */4 * * *` UTC. There is one flow per chain:

- `ronin-stablecoin-epoch-base`
- `ronin-stablecoin-epoch-bnb`
- `ronin-stablecoin-epoch-monad`

The allowlist is `ronin/stablecoins/ronin-selected.csv`. The broader DefiLlama union of stablecoins on Monad, Base, and BNB Chain is `ronin/stablecoins/monad-base-bnb.csv`. The cron definition is `ronin/orchestrator/cronjob-flows.json`. `ronin/orchestrator/plan_ronin_swaps.py` reads that file and prints the dry-run plan.

### Tokens on the cron flows

Each quote below is the destination used in the saved quote snapshots. USDC is quoted into USDT, except on Monad, where USDC is quoted into USDT0. Every other listed token is quoted into USDC.

**Base**, swap size $0.10, through Bushido router `0x99977791B2634b669967CeDe05D213fe555b3546`:

| Token | Peg | Issuer | Token address | Quoted into |
|---|---|---|---|---|
| tGBP | GBP | BCP Technologies | `0x27f6c8289550fCE67f6B50BeD1F519966aFE5287` | USDC |
| USDC | USD | Circle | `0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913` | USDT |
| USDT | USD | Tether | `0xfde4C96c8593536E31F229EA8f37b2ADa2699bb2` | USDC |
| USDe | USD | Ethena | `0x5d3a1Ff2b6BAb83b63cd9AD0787074081a52ef34` | USDC |
| USDS | USD | Sky | `0x820C137fa70C8691f0e44Dc420a5e53c168921Dc` | USDC |
| DAI | USD | Sky | `0x50c5725949A6F0c72E6C4a641F24049A917DB0Cb` | USDC |
| RLUSD | USD | Ripple | `0x8d58c0c60b8d6b88fa98b291a646db34d0f98258` | USDC |
| OUSD | USD | Open USD | `0xB2000000000000000000002fEb517dFeC7415344` | USDC |
| CADD | CAD | Tetra Digital | `0x16F93eBC5320C89EfC8701577efe49d14A276a06` | USDC |

Base DAI was added at request. DefiLlama lists DAI on BNB Chain, not on Base. The Base address above is the bridged DAI used in the saved quotes, not DAI+.

A Base swap is planned only when `l1BaseFee` from the GasPriceOracle `0x420000000000000000000000000000000000000F` is at or below 0.08 gwei. If it is higher, the epoch does not swap at open. The flow rechecks during that four-hour epoch, and skips the epoch if the fee never drops. This gate is a plan rule. It does not execute a swap.

**BNB Chain**, through the same Bushido router `0x99977791B2634b669967CeDe05D213fe555b3546`:

| Token | Peg | Issuer | Token address | Quoted into |
|---|---|---|---|---|
| tGBP | GBP | BCP Technologies | `0x27f6c8289550fCE67f6B50BeD1F519966aFE5287` | USDC |
| USDC | USD | Circle | `0x8AC76a51cc950d9822D68b83fE1Ad97B32Cd580d` | USDT |
| USDT | USD | Tether | `0x55d398326f99059fF775485246999027B3197955` | USDC |
| AUSD | USD | Agora | `0x00000000eFE302BEAA2b3e6e1b18d08D69a9012a` | USDC |
| USDe | USD | Ethena | `0x5d3a1Ff2b6BAb83b63cd9AD0787074081a52ef34` | USDC |
| DAI | USD | Sky | `0x1AF3F329e8BE154074D8769D1FFa4eE058B1DBc3` | USDC |
| USDAT | USD | Saturn | `0x0Bb150DFa86EA5d7742F07FEfCD8E8edA81D64eF` | USDC |

**Monad**, aggregator quotes only. The Monad Bushido router `0x7779995984A2B01bac368c4Ee5142eBE39605973` was dropped, so this flow does not route through it:

| Token | Peg | Issuer | Token address | Quoted into |
|---|---|---|---|---|
| GBPm | GBP | Mento | `0x39bb4E0a204412bB98e821d25e7d955e69d40Fd1` | USDC |
| USDC | USD | Circle | `0x754704Bc059F8C67012fEd69BC8A327a5aafb603` | USDT0 |
| USDT | USD | Tether | `0xe7cd86e13AC4309349F30B3435a9d337750fC82D` | USDC |
| AUSD | USD | Agora | `0x00000000eFE302BEAA2b3e6e1b18d08D69a9012a` | USDC |
| USDe | USD | Ethena | `0x5d3a1Ff2b6BAb83b63cd9AD0787074081a52ef34` | USDC |
| MUSD | USD | MetaMask | `0xacA92E438df0B2401fF60dA7E4337B687a2435DA` | USDC |
| USDAT | USD | Saturn | `0x0Bb150DFa86EA5d7742F07FEfCD8E8edA81D64eF` | USDC |

These selected tokens are not on a chain flow:

| Token | Why it is out |
|---|---|
| GBPA | Removed from Base. Cent-size quotes returned only a small fraction of the input. |
| USDG | Not listed by DefiLlama on Monad, Base, or BNB Chain. |
| CADm | Not listed on Monad, Base, or BNB Chain. DefiLlama lists Celo. |

### Resources used to plan a swap

Each chain flow does the same planning steps, then records the plan without executing it:

1. Open the epoch and record it.
2. Load the stablecoin allowlist from `ronin/stablecoins/ronin-selected.csv`.
3. Keep only the tokens eligible on that chain.
4. Reject anything that is not a stablecoin.
5. Choose an aggregator by the highest quoted amount out. Prefer Velora when it is within 20 bps of the best quote.
6. On Base and BNB Chain, plan the call through the Bushido router `executeSwap`.
7. On Base only, check the L1 base fee gate.
8. Plan the stablecoin swaps with execute and broadcast false.
9. Record the plan and close the epoch.

Resources those steps read:

| Resource | What it supplies |
|---|---|
| `ronin/orchestrator/cronjob-flows.json` | Schedule, allowlist, per-chain tokens, routers, quote rule, gas gate, and dry-run flags. |
| `ronin/stablecoins/ronin-selected.csv` | The selected stablecoins and the chains Ronin uses them on. |
| `ronin/stablecoins/monad-base-bnb.csv` | DefiLlama union of 181 stablecoins associated with Monad, Base, or BNB Chain. |
| [Bushido dApp](https://bushido-dapp.onrender.com) | Aggregator list, router addresses, slippage options, and quote ranking. Snapshot saved in `ronin/orchestrator/bushido-aggregators-routers.json`. |
| `ronin/orchestrator/hundred-dollar-quotes.json` and `hundred-dollar-quotes.csv` | Saved $100 dry-run quotes. |
| `ronin/orchestrator/cent-quotes.json` | Saved 1 cent and 5 cent dry-run quotes. |
| `ronin/orchestrator/base-cent-quotes.json` | Saved Base 5 cent and 10 cent dry-run quotes. |
| DefiLlama stablecoins list | Which selected coins DefiLlama associates with each chain. |
| Base GasPriceOracle `0x420000000000000000000000000000000000000F` | `l1BaseFee`, used by the Base gas gate. |

Bushido ranks sources by quoted amount out, not by a separate slippage metric. Slippage tolerance on that site can be 0.1%, 0.5%, or 1%. The default, and the tolerance recorded for Ronin, is 0.5%. The Bushido partner fee recorded in the snapshot is 25 bps on Velora, KyberSwap, 0x, and 1inch, for partner `0xBA397fAae1D5Fe10C0356f2e585bef34577ab111`. The Bushido router fee on Base and BNB Chain is 30 bps.

Bushido router call, planned but not sent:

```
executeSwap(address targetRouter,address tokenIn,address tokenOut,uint256 amountIn,uint256 minAmountOut,address recipient,uint256 deadline,bytes swapCalldata)
```

Approved aggregator targets on the Base and BNB Chain Bushido router:

| Aggregator | Address |
|---|---|
| KyberSwap | `0x6131B5fae19EA4f9D964eAc0408E4408b66337b5` |
| LI.FI | `0x1231DEB6f5749EF6cE6943a275A1D3E7486F4EaE` |
| Velora | `0x6A000F20005980200259B80c5102003040001068` |
| 1inch | `0x111111125421cA6dc452d289314280a0f8842A65` |
| 0x | `0x0000000000001fF3684f28c67538d4D072C22734` |

Aerodrome `0xcF77a3Ba9A5CA399B7c97c74d54e5b1Beb874E43` is listed by Bushido on Base, but it is not an approved target on the Bushido router.

Sources Bushido lists, which are quote sources rather than all approved router targets:

- Base: Aerodrome, Uniswap, KyberSwap, LI.FI, Velora, Coinbase, 1inch, Fusion, 0x, Zerion.
- Monad: LI.FI, KyberSwap, 1inch, Fusion, 0x.
- BNB Chain: LI.FI, KyberSwap, Velora, 1inch, 0x.

RPC URLs listed on the Bushido site:

- Base: `https://mainnet.base.org`, `https://base.api.pocket.network`, `https://base.drpc.org`, `https://base-rpc.publicnode.com`, `https://base-mainnet.public.blastapi.io`
- Monad: `https://rpc.monad.xyz`, `https://monad-mainnet.drpc.org`
- BNB Chain: `https://bsc-rpc.publicnode.com`, `https://bsc-dataseed.bnbchain.org`, `https://bsc-mainnet.public.blastapi.io`, `https://bsc-dataseed.binance.org`, `https://bsc-dataseed1.defibit.io`, `https://bsc-dataseed1.ninicoin.io`, `https://bsc-dataseed2.binance.org`, `https://bsc-dataseed3.binance.org`, `https://bsc-dataseed4.binance.org`, `https://1rpc.io/bnb`, `https://bsc.drpc.org`

## Tests

From each project folder:

```
forge test
```

Sensei's suite has 34 tests, including fuzz tests and an invariant test that every USDC is accounted for. They cover job creation with the three roles, funding, Ronin submitting the record, a mismatched deliverable, provider-only submission, Sensei's inability to complete or reject a submitted or funded job, rejection while Open, evaluator completion and rejection, bad epoch, bad chain, empty record, unset roles, duplicates, owner-only calls, funding checks, unknown jobs, withdrawals, two-step ownership, reopening a record, and the fixed kernel.

Meshuka has 44 tests, Ronin has 38, and `acp` has 28, including an invariant test that the kernel always holds exactly the budgets of its live jobs.

## License

MIT, see `LICENSE`. `lib/openzeppelin-contracts` and each `lib/forge-std` keep their own licenses.
