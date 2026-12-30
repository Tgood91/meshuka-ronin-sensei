# Ronin ERC-8004 identity NFT

This Foundry project is a separate ERC-8004 identity registry for the agent named **Ronin**.

It is not the Meshuka evaluator. Meshuka stays ACP / ERC-8183 only, in `/workspace/meshuka-erc8183/`. This project does not import, depend on, or modify those contracts.

"ERC80204" is treated as ERC-8004, the Trustless Agents identity NFT. There is no NFT standard called ERC-80204. EIP-8024 is EVM stack opcodes and is not implemented here.

Nothing in this project has been deployed or broadcast.

## What Ronin is

Ronin is a cron-job flow follower that swaps only stablecoins at fixed intervals: every four hours, which is six epochs per day. It swaps stablecoins only, including Canadian, US, British, and other fiat stablecoins, such as AUSD on Base and Monad.

The NFT is Ronin's on-chain identity handle. It does not run the cron job and it does not execute swaps.

## Intended chain

The intended chain is Ronin, the EVM chain:

- Ronin mainnet chain id: 2020
- Saigon testnet: Ronin docs currently list chain id 202601. Older references used 2021. Neither testnet id is used here.

No deployment address exists.

## Files

- `src/IdentityRegistry.sol` — local ERC-721 identity registry
- `registration/ronin.json` — local registration file for Ronin. Not hosted.
- `test/IdentityRegistry.t.sol` — registration, URI, ownership, transfer, and agent-wallet tests

## Identity registry behavior

The registry follows ERC-8004 Identity Registry behavior:

- One ERC-721 per agent. `tokenId` is `agentId`, assigned from 0 upward.
- `tokenURI` is the `agentURI` and is meant to point at a registration file.
- `register()`, `register(string agentURI)`, and `register(string agentURI, MetadataEntry[] metadata)`
- `setAgentURI`
- `getMetadata` / `setMetadata`
- Reserved `agentWallet` starts as the registering owner and cannot be set through `setMetadata` or the metadata register overload
- `setAgentWallet(agentId, newWallet, deadline, signature)` requires an EIP-712 signature from an EOA wallet, or an ERC-1271 signature from a contract wallet
- `getAgentWallet` / `unsetAgentWallet`
- Transfer clears `agentWallet` to the zero address. The new owner must verify a wallet again.

EIP-712 domain name is `ERC8004IdentityRegistry`, version `1`. The signed struct is `AgentWalletSet(uint256 agentId,address newWallet,address owner,uint256 nonce,uint256 deadline)`, where `nonce` is `walletNonces(agentId)`. The shared ERC-8004 registry on Base uses the same struct without `nonce`, so a signature made for one is rejected by the other. Ronin's live agent uses the shared registry's format. The deadline may be at most 5 minutes ahead, also matching that reference. The ERC-8004 text itself does not spell out the struct or the 5 minute cap.

The caller of `setAgentWallet`, `unsetAgentWallet`, `setAgentURI`, and `setMetadata` must be the token owner or an approved operator.

## Registration file

`registration/ronin.json` is a local JSON file. Its image is the placeholder `placeholder:ronin-image-not-hosted`. The cron service endpoint is `local:ronin-cron-not-hosted`. Neither is a hosted URL.

`registrations` is empty because the registry is not deployed.

AUSD on Base and Monad is named because Agora's contract deployments page lists AUSD on both networks. No token contract addresses are included. No Canadian or British stablecoin ticker is listed, because none was verified.

## Build and test

```bash
export PATH="$HOME/.foundry/bin:$PATH"
cd /workspace/ronin-erc8004
forge build
forge test --fuzz-runs 50000
```

Optimizer runs: 7777. Fuzz runs: 50,000. Do not deploy or broadcast.

## Stablecoin set

Ronin swaps stablecoins only, on a four-hour schedule (six epochs per day).

`stablecoins/monad-base-bnb.csv` lists the 181 stablecoins that DefiLlama associates with Monad, Base, or BNB Chain, from the DefiLlama stablecoins snapshot on 2026-12-25. This is the union of those three chains, not only the coins that exist on all three. Seven coins are listed on all three: USDT, USDC, USDe, apxUSD, FRXUSD, rUSD, and USDeAD.

Six entries are associated with one of those chains but currently show zero supply there: QCAD on Base, SoFiUSD on Monad, and Binance USD, USBD, USDT+, and TerraClassicUSD on BNB Chain.

No swaps were executed and nothing was deployed.

The cron tokens and the resources used to plan a swap are listed in the repository root `README.md`, under "Ronin cron tokens and swap resources".
