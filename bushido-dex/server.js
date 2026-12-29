import express from 'express';
import cors from 'cors';
import dotenv from 'dotenv';
import path from 'node:path';
import fs from 'node:fs';
import { fileURLToPath } from 'node:url';
import { ethers } from 'ethers';

import { CHAINS, SOURCE_META, NATIVE_SENTINEL, QUOTE_TIMEOUT_MS } from './src/dex/chains.js';
import { FEE_RECIPIENT, FEE_BPS, FEE_ENABLED } from './src/dex/fee.js';
import { DOJO, loadDojo, loadMonBalance } from './src/dojo/dojo-core.js';

import { createHealthz } from './server/healthz.js';
import { createLimiter, proxyInfo } from './server/limits.js';
import { disabledSources, switchesMiddleware } from './server/switches.js';
import { createPerks } from './server/perks.js';
import { createWarriors } from './server/warriors.js';
import { createFaucet, faucetRoutes } from './server/faucet.js';
import { logOps, recentOps, opsConfigured } from './server/ops.js';
import {
  NEAR_CHAINS,
  bridgeTokens,
  resolveAsset,
  dryQuote,
  wetQuote,
  submitDeposit,
  getStatus,
} from './server/near.js';
import {
  STARGATE_CHAINS,
  stargateTokens,
  stargateQuote,
  stargateBuildTx,
} from './server/stargate.js';
import { RELAY_CHAINS, relayTokens, relayQuote, relayStatus } from './server/relay.js';
import { aoriTokens, aoriQuote, aoriSignData, aoriSubmit, aoriStatus } from './server/aori.js';
import { bridgeHealth } from './server/bridge-health.js';
import {
  getVirtueScores,
  virtueMeta,
  listStrategies,
  strategySignal,
  STRATEGY_IDS,
  dashboardData,
} from './server/bushido.js';
import { macroFeed, getMarket, blend } from './server/macro.js';
import { createAgentJob, agentConfig } from './server/agent-job.js';
import { a2aRoutes, A2A_PATH } from './server/a2a.js';
import { mcpRoutes, MCP_PATH } from './server/mcp.js';
import { createIntel, unsupportedAnswer } from './server/intel-live.js';
import { merklRewards, merklClaimData, merklOpportunities } from './server/merkl.js';
import { searchTokens, tokenByAddress, chainSummary } from './server/tokens.js';
import { UNISWAP_CHAINS, uniswapQuote, uniswapBuildSwap, uniswapConfigured } from './server/uniswap.js';
import { oneinchQuote, oneinchSwap, oneinchAuthToken } from './server/oneinch.js';
import { zerionQuote, zerionSupported } from './server/zerion.js';
import { createZeroxProxy, zeroxKey } from './server/zerox.js';
import { createFusionRelay } from './server/fusion-relay.js';

dotenv.config();

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const app = express();
const PORT = Number(process.env.PORT || 8080);
const HOST = process.env.K_SERVICE ? '0.0.0.0' : '127.0.0.1';

const TRUST_PROXY = process.env.TRUST_PROXY?.trim();
if (TRUST_PROXY) {
  app.set('trust proxy', /^\d+$/.test(TRUST_PROXY) ? Number(TRUST_PROXY) : TRUST_PROXY);
}

app.use(express.json({ limit: '64kb' }));
app.use(
  cors({
    origin: process.env.CORS_ORIGIN?.split(',').map((s) => s.trim()).filter(Boolean) || true,
    maxAge: 600,
  }),
);

const perks = createPerks();
const warriorsRoster = createWarriors();
const faucet = createFaucet();
const faucetHandlers = faucetRoutes(faucet);
const intel = createIntel();

app.use('/api', createLimiter({ perkMultiplier: (req) => (perks.fromReq(req) ? perks.multiplier : 1) }));
app.use('/api', switchesMiddleware());

// Hourly ETH-USD closes from Coinbase Exchange public candles API (cached 5 min)
let ethCloses = { at: 0, data: [] };
async function getEthCloses() {
  if (Date.now() - ethCloses.at < 5 * 60_000 && ethCloses.data.length) return ethCloses.data;
  const r = await fetch('https://api.exchange.coinbase.com/products/ETH-USD/candles?granularity=3600', {
    headers: { 'User-Agent': 'bushido-dex/2.0' },
    signal: AbortSignal.timeout(10000),
  });
  if (!r.ok) throw new Error(`candles ${r.status}`);
  const rows = await r.json();
  const data = rows.slice(0, 72).map((c) => Number(c[4])).reverse();
  ethCloses = { at: Date.now(), data };
  return data;
}

const marketReady = async () => {
  const m = await getMarket();
  return m.factors.some((f) => f.id === 'eth' && f.available)
    ? { ready: true }
    : { ready: false, reason: 'Market data is unavailable right now, so hiring is paused. Nothing is charged.' };
};

const agent = createAgentJob({ getMacro: macroFeed, blend, marketReady });

function serverKeys() {
  const vault = fs.existsSync(process.env.JARVIS_AUTHD_SOCK || '/run/hatch/auth/authd.sock');
  return {
    uniswap: uniswapConfigured(),
    oneinch: Boolean(process.env.ONEINCH_API_KEY?.trim()) || vault,
    fusion: Boolean(process.env.ONEINCH_API_KEY?.trim()) || vault,
    zerion: Boolean(process.env.ZERION_API_KEY?.trim()),
    coinbase: Boolean(process.env.CDP_API_KEY_ID?.trim() && process.env.CDP_API_KEY_SECRET?.trim()),
    agentPayments: agent.enabled,
    zerox: Boolean(zeroxKey()),
    faucet: faucet.enabled,
    etherscan: Boolean(process.env.ETHERSCAN_API_KEY?.trim()),
  };
}

/* ==================== Health & Chain Registry ==================== */

app.get('/healthz', createHealthz({ distDir: path.join(__dirname, 'dist') }));

app.get('/api/health', (req, res) => {
  res.json({
    ok: true,
    keys: serverKeys(),
    disabled: disabledSources(),
    fee: { enabled: FEE_ENABLED, bps: FEE_BPS, pct: FEE_BPS / 100, recipient: FEE_RECIPIENT },
    proxy: proxyInfo(req, app.get('trust proxy')),
    time: new Date().toISOString(),
  });
});

app.get('/api/chains', (_req, res) => {
  res.json({
    chains: CHAINS,
    sources: SOURCE_META,
    fee: { enabled: FEE_ENABLED, bps: FEE_BPS, pct: FEE_BPS / 100, recipient: FEE_RECIPIENT },
    dojo: DOJO,
    keys: serverKeys(),
  });
});

/* ==================== Live Multi-Source Quote Aggregator ==================== */

const ZERO_ADDR = '0x0000000000000000000000000000000000000000';
const QUOTE_TAKER_FALLBACK = '0x0000000000000000000000000000000000000001';
const KYBER_HEADERS = { 'x-client-id': 'bushido-dapp' };

function withTimeout(promise, ms, label) {
  return Promise.race([
    promise,
    new Promise((_, rej) => setTimeout(() => rej(new Error(`timeout (${label})`)), ms)),
  ]);
}

async function getRpcProvider(chain) {
  for (const rpc of chain.rpcs) {
    try {
      const p = new ethers.JsonRpcProvider(rpc, chain.chainId, { staticNetwork: true });
      await withTimeout(p.getBlockNumber(), 4500, 'rpc');
      return p;
    } catch {
      /* try next rpc */
    }
  }
  throw new Error(`No RPC reachable for ${chain.label}`);
}

async function quoteKyber(chain, tokenIn, tokenOut, amountInWei) {
  if (!chain.kyberName) return null;
  const inAddr = tokenIn.isNative ? NATIVE_SENTINEL : tokenIn.address;
  const outAddr = tokenOut.isNative ? NATIVE_SENTINEL : tokenOut.address;
  const url = `https://aggregator-api.kyberswap.com/${chain.kyberName}/api/v1/routes?tokenIn=${inAddr}&tokenOut=${outAddr}&amountIn=${amountInWei}&gasInclude=true`;
  const r = await fetch(url, { headers: KYBER_HEADERS, signal: AbortSignal.timeout(QUOTE_TIMEOUT_MS) });
  if (!r.ok) throw new Error(`KyberSwap ${r.status}`);
  const j = await r.json();
  const rs = j?.data?.routeSummary;
  if (!rs?.amountOut) return null;
  return {
    source: 'kyberswap',
    amountOut: String(rs.amountOut),
    amountOutUsd: Number(rs.amountOutUsd || 0),
    gasUsd: Number(rs.gasUsd || 0),
    routeHops: Array.isArray(rs.route) ? rs.route.length : 1,
    raw: rs,
  };
}

async function quoteLifi(chain, tokenIn, tokenOut, amountInWei, wallet, slippageBps) {
  const fromToken = tokenIn.isNative ? ZERO_ADDR : tokenIn.address;
  const toToken = tokenOut.isNative ? ZERO_ADDR : tokenOut.address;
  const slip = ((slippageBps ?? 50) / 10000).toFixed(4);
  const fromAddress = /^0x[0-9a-fA-F]{40}$/.test(wallet || '') ? wallet : QUOTE_TAKER_FALLBACK;
  const url = `https://li.quest/v1/quote?fromChain=${chain.chainId}&toChain=${chain.chainId}&fromToken=${fromToken}&toToken=${toToken}&fromAmount=${amountInWei}&fromAddress=${fromAddress}&slippage=${slip}`;
  const r = await fetch(url, { signal: AbortSignal.timeout(QUOTE_TIMEOUT_MS) });
  if (!r.ok) {
    const err = await r.json().catch(() => ({}));
    throw new Error(err?.message || `LI.FI ${r.status}`);
  }
  const j = await r.json();
  if (!j?.estimate?.toAmount) return null;
  return {
    source: 'lifi',
    amountOut: String(j.estimate.toAmount),
    amountOutUsd: Number(j.estimate.toAmountUSD || 0),
    gasUsd: Number(j.estimate.gasCosts?.[0]?.amountUSD || 0),
    tool: j.toolDetails?.name || j.tool || 'LI.FI',
    raw: j.transactionRequest || null,
  };
}

async function quoteVelora(chain, tokenIn, tokenOut, amountInWei) {
  if (chain.key === 'monad' || chain.key === 'ink') return null;
  const src = tokenIn.isNative ? NATIVE_SENTINEL : tokenIn.address;
  const dst = tokenOut.isNative ? NATIVE_SENTINEL : tokenOut.address;
  let url = `https://api.paraswap.io/prices?network=${chain.chainId}&srcToken=${src}&destToken=${dst}&amount=${amountInWei}&side=SELL&version=6.2&srcDecimals=${tokenIn.decimals}&destDecimals=${tokenOut.decimals}`;
  if (FEE_ENABLED) {
    url += `&partner=${FEE_RECIPIENT}&partnerAddress=${FEE_RECIPIENT}&partnerFeeBps=${FEE_BPS}`;
  }
  const r = await fetch(url, { signal: AbortSignal.timeout(QUOTE_TIMEOUT_MS) });
  if (!r.ok) {
    const err = await r.json().catch(() => ({}));
    throw new Error(err?.error || `Velora ${r.status}`);
  }
  const j = await r.json();
  const pr = j?.priceRoute;
  if (!pr?.destAmount) return null;
  return {
    source: 'velora',
    amountOut: String(pr.destAmount),
    amountOutUsd: Number(pr.destUSD || 0),
    gasUsd: Number(pr.gasCostUSD || 0),
    raw: pr,
  };
}

async function quoteAerodrome(chain, tokenIn, tokenOut, amountInWei) {
  if (!chain.aero) return null;
  const rp = await getRpcProvider(chain);
  try {
    const abi = [
      'function getAmountsOut(uint256,tuple(address from,address to,bool stable,address factory)[]) view returns (uint256[])',
    ];
    const router = new ethers.Contract(chain.aero.v2Router, abi, rp);
    const cands = [];
    for (const stable of [false, true]) {
      try {
        const routes = [{ from: tokenIn.address, to: tokenOut.address, stable, factory: chain.aero.v2Factory }];
        const amts = await router.getAmountsOut.staticCall(BigInt(amountInWei), routes);
        const out = amts[amts.length - 1];
        if (out > 0n) cands.push({ kind: stable ? 'v2-stable' : 'v2-volatile', amountOut: out, routes });
      } catch {
        /* no pool */
      }
    }
    if (!cands.length) return null;
    cands.sort((a, b) => (a.amountOut < b.amountOut ? 1 : -1));
    return {
      source: 'aerodrome',
      amountOut: cands[0].amountOut.toString(),
      poolKind: cands[0].kind,
      raw: { kind: cands[0].kind, routes: cands[0].routes, router: chain.aero.v2Router },
    };
  } finally {
    rp.destroy?.();
  }
}

async function quoteVelodrome(chain, tokenIn, tokenOut, amountInWei) {
  if (!chain.velo) return null;
  const rp = await getRpcProvider(chain);
  try {
    const cands = [];
    if (chain.velo.v2Factory && chain.velo.v2Router) {
      const fac = new ethers.Contract(
        chain.velo.v2Factory,
        ['function getPool(address,address,bool) view returns (address)'],
        rp,
      );
      const rou = new ethers.Contract(
        chain.velo.v2Router,
        ['function getAmountsOut(uint256,tuple(address from,address to,bool stable)[]) view returns (uint256[])'],
        rp,
      );
      for (const stable of [false, true]) {
        try {
          const pool = await fac.getPool(tokenIn.address, tokenOut.address, stable);
          if (pool === ethers.ZeroAddress) continue;
          const routes = [{ from: tokenIn.address, to: tokenOut.address, stable }];
          const amts = await rou.getAmountsOut.staticCall(BigInt(amountInWei), routes);
          const out = amts[amts.length - 1];
          if (out > 0n) cands.push({ kind: stable ? 'v2-stable' : 'v2-volatile', amountOut: out, routes, router: chain.velo.v2Router });
        } catch {
          /* skip */
        }
      }
    }
    if (!cands.length) return null;
    cands.sort((a, b) => (a.amountOut < b.amountOut ? 1 : -1));
    return {
      source: 'velodrome',
      amountOut: cands[0].amountOut.toString(),
      poolKind: cands[0].kind,
      raw: { kind: cands[0].kind, routes: cands[0].routes, router: cands[0].router },
    };
  } finally {
    rp.destroy?.();
  }
}

app.post('/api/quote', async (req, res) => {
  try {
    const {
      chainKey,
      fromSymbol,
      toSymbol,
      fromToken: customFrom,
      toToken: customTo,
      amountInWei,
      wallet,
      slippageBps = 50,
      disabled = [],
    } = req.body || {};
    const chain = CHAINS[chainKey];
    if (!chain) return res.status(400).json({ error: `Unknown chain: ${chainKey}` });
    const resolveTok = (sym, custom) => {
      const known = chain.tokens.find((t) => t.symbol === sym);
      if (known) return known;
      if (custom && /^0x[0-9a-fA-F]{40}$/.test(String(custom.address || ''))) {
        return {
          symbol: String(custom.symbol || 'CUSTOM').slice(0, 24),
          address: ethers.getAddress(custom.address),
          decimals: Number.isInteger(Number(custom.decimals)) ? Number(custom.decimals) : 18,
          isNative: Boolean(custom.isNative),
          isCustom: true,
        };
      }
      return null;
    };
    const tokenIn = resolveTok(fromSymbol, customFrom);
    const tokenOut = resolveTok(toSymbol, customTo);
    if (!tokenIn || !tokenOut) return res.status(400).json({ error: 'Unknown token pair' });
    if (tokenIn.address.toLowerCase() === tokenOut.address.toLowerCase() && Boolean(tokenIn.isNative) === Boolean(tokenOut.isNative)) {
      return res.status(400).json({ error: 'Pick two different tokens' });
    }
    if (!/^[1-9]\d{0,39}$/.test(String(amountInWei || ''))) {
      return res.status(400).json({ error: 'Enter a valid amount' });
    }

    const disabledSet = new Set(Array.isArray(disabled) ? disabled : []);
    const keys = serverKeys();
    const t0 = Date.now();

    const jobs = chain.sources.map(async (src) => {
      const start = Date.now();
      if (disabledSet.has(src)) return { source: src, ok: false, skipped: true, reason: 'Turned off' };
      try {
        let q = null;
        if (src === 'kyberswap') q = await withTimeout(quoteKyber(chain, tokenIn, tokenOut, amountInWei), QUOTE_TIMEOUT_MS, src);
        else if (src === 'lifi') q = await withTimeout(quoteLifi(chain, tokenIn, tokenOut, amountInWei, wallet, slippageBps), QUOTE_TIMEOUT_MS, src);
        else if (src === 'velora') q = await withTimeout(quoteVelora(chain, tokenIn, tokenOut, amountInWei), QUOTE_TIMEOUT_MS, src);
        else if (src === 'aerodrome') q = await withTimeout(quoteAerodrome(chain, tokenIn, tokenOut, amountInWei), QUOTE_TIMEOUT_MS, src);
        else if (src === 'velodrome') q = await withTimeout(quoteVelodrome(chain, tokenIn, tokenOut, amountInWei), QUOTE_TIMEOUT_MS, src);
        else if (src === 'uniswap') {
          if (!keys.uniswap) return { source: src, ok: false, needsKey: true, reason: 'API key not set' };
          const uq = await withTimeout(
            uniswapQuote({
              chainId: chain.chainId,
              tokenIn: tokenIn.isNative ? ZERO_ADDR : tokenIn.address,
              tokenOut: tokenOut.isNative ? ZERO_ADDR : tokenOut.address,
              amountAtomic: String(amountInWei),
              taker: /^0x[0-9a-fA-F]{40}$/.test(wallet || '') ? wallet : QUOTE_TAKER_FALLBACK,
              slippageBps: Number(slippageBps),
            }),
            QUOTE_TIMEOUT_MS,
            src,
          );
          q = uq?.amountOut ? { source: 'uniswap', amountOut: String(uq.amountOut), gasUsd: Number(uq.gasUsd || 0), raw: uq } : null;
        } else if (src === 'oneinch') {
          if (!keys.oneinch) return { source: src, ok: false, needsKey: true, reason: 'API key not set' };
          const iq = await withTimeout(
            oneinchQuote({
              chainId: chain.chainId,
              src: tokenIn.isNative ? NATIVE_SENTINEL : tokenIn.address,
              dst: tokenOut.isNative ? NATIVE_SENTINEL : tokenOut.address,
              amountAtomic: String(amountInWei),
            }),
            QUOTE_TIMEOUT_MS,
            src,
          );
          q = iq?.dstAmount ? { source: 'oneinch', amountOut: String(iq.dstAmount), raw: iq } : null;
        } else if (src === 'fusion') {
          if (tokenIn.isNative) return { source: src, ok: false, skipped: true, reason: 'ERC-20 sells only' };
          if (!keys.fusion) return { source: src, ok: false, needsKey: true, reason: 'API key not set' };
          return { source: src, ok: false, reason: 'Connect wallet for gasless Fusion' };
        } else if (src === 'zerox') {
          if (!keys.zerox) return { source: src, ok: false, needsKey: true, reason: 'API key not set' };
          return { source: src, ok: false, reason: 'Connect wallet for 0x quote' };
        } else if (src === 'zerion') {
          if (!keys.zerion) return { source: src, ok: false, needsKey: true, reason: 'API key not set' };
          const zq = await withTimeout(
            zerionQuote({
              chainId: chain.chainId,
              tokenIn: tokenIn.isNative ? 'native' : tokenIn.address,
              tokenOut: tokenOut.isNative ? 'native' : tokenOut.address,
              amountHuman: ethers.formatUnits(BigInt(amountInWei), tokenIn.decimals),
              taker: wallet,
              slippageBps: Number(slippageBps),
            }),
            QUOTE_TIMEOUT_MS,
            src,
          );
          q = zq?.amountOut ? { source: 'zerion', amountOut: String(zq.amountOut), raw: zq } : null;
        } else if (src === 'coinbase') {
          if (!keys.coinbase) return { source: src, ok: false, needsKey: true, reason: 'API key not set' };
          return { source: src, ok: false, reason: 'Connect wallet for CDP swap' };
        }

        if (!q || BigInt(q.amountOut) <= 0n) {
          return { source: src, ok: false, ms: Date.now() - start, reason: 'No liquidity' };
        }
        return { source: src, ok: true, ms: Date.now() - start, quote: q };
      } catch (e) {
        return { source: src, ok: false, ms: Date.now() - start, reason: String(e?.message || 'Error').slice(0, 80) };
      }
    });

    const all = await Promise.all(jobs);
    const good = all
      .filter((r) => r.ok)
      .sort((a, b) => (BigInt(a.quote.amountOut) < BigInt(b.quote.amountOut) ? 1 : -1));

    res.json({
      chainKey,
      fromToken: tokenIn,
      toToken: tokenOut,
      amountInWei: String(amountInWei),
      slippageBps: Number(slippageBps),
      feeBps: FEE_ENABLED ? FEE_BPS : 0,
      feeRecipient: FEE_RECIPIENT,
      elapsedMs: Date.now() - t0,
      best: good[0] || null,
      good,
      all,
    });
  } catch (e) {
    res.status(502).json({ error: String(e?.message || e).slice(0, 200) });
  }
});

app.post('/api/swap/build', async (req, res) => {
  try {
    const { source, chainKey, fromSymbol, toSymbol, amountInWei, wallet, slippageBps = 50, raw } = req.body || {};
    const chain = CHAINS[chainKey];
    if (!chain) return res.status(400).json({ error: 'Unknown chain' });
    if (!/^0x[0-9a-fA-F]{40}$/.test(String(wallet || ''))) return res.status(400).json({ error: 'Connect wallet first' });
    const tokenIn = chain.tokens.find((t) => t.symbol === fromSymbol);
    const tokenOut = chain.tokens.find((t) => t.symbol === toSymbol);
    if (!tokenIn || !tokenOut) return res.status(400).json({ error: 'Unknown token pair' });

    if (source === 'kyberswap') {
      const r = await fetch(`https://aggregator-api.kyberswap.com/${chain.kyberName}/api/v1/route/build`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', ...KYBER_HEADERS },
        body: JSON.stringify({
          routeSummary: raw,
          sender: wallet,
          recipient: wallet,
          slippageTolerance: Number(slippageBps),
          deadline: Math.floor(Date.now() / 1000) + 1200,
          ...(FEE_ENABLED
            ? { chargeFeeBy: 'currency_in', isInBps: true, feeAmount: FEE_BPS, feeReceiver: FEE_RECIPIENT }
            : {}),
        }),
        signal: AbortSignal.timeout(12000),
      });
      const j = await r.json();
      const tx = j?.data;
      if (!tx?.data || !tx?.routerAddress) throw new Error(j?.message || 'KyberSwap build failed');
      return res.json({
        tx: { to: tx.routerAddress, data: tx.data, value: String(tx.transactionValue || '0'), spender: tx.routerAddress },
      });
    }

    if (source === 'lifi') {
      if (!raw?.data || !raw?.to) throw new Error('LI.FI transaction payload missing; requote with wallet connected');
      return res.json({
        tx: { to: raw.to, data: raw.data, value: String(raw.value || '0'), spender: raw.to },
      });
    }

    if (source === 'velora') {
      const r = await fetch(`https://api.paraswap.io/transactions/${chain.chainId}?ignoreChecks=true`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          srcToken: tokenIn.isNative ? NATIVE_SENTINEL : tokenIn.address,
          destToken: tokenOut.isNative ? NATIVE_SENTINEL : tokenOut.address,
          srcDecimals: tokenIn.decimals,
          destDecimals: tokenOut.decimals,
          srcAmount: raw.srcAmount,
          priceRoute: raw,
          userAddress: wallet,
          receiver: wallet,
          slippage: Number(slippageBps),
          ...(FEE_ENABLED
            ? { partner: FEE_RECIPIENT, partnerAddress: FEE_RECIPIENT, partnerFeeBps: FEE_BPS, isDirectFeeTransfer: true }
            : {}),
        }),
        signal: AbortSignal.timeout(12000),
      });
      const j = await r.json();
      if (!j?.data || !j?.to) throw new Error(j?.error || 'Velora build failed');
      return res.json({ tx: { to: j.to, data: j.data, value: String(j.value || '0'), spender: j.to } });
    }

    if (source === 'aerodrome' && raw?.routes) {
      const iface = new ethers.Interface([
        'function swapExactETHForTokens(uint256,tuple(address from,address to,bool stable,address factory)[],address,uint256) payable returns (uint256[])',
        'function swapExactTokensForTokens(uint256,uint256,tuple(address from,address to,bool stable,address factory)[],address,uint256) returns (uint256[])',
      ]);
      const deadline = Math.floor(Date.now() / 1000) + 900;
      const minOut = (BigInt(req.body.amountOut || '0') * BigInt(10000 - Number(slippageBps))) / 10000n;
      const data = tokenIn.isNative
        ? iface.encodeFunctionData('swapExactETHForTokens', [minOut, raw.routes, wallet, deadline])
        : iface.encodeFunctionData('swapExactTokensForTokens', [BigInt(amountInWei), minOut, raw.routes, wallet, deadline]);
      return res.json({
        tx: { to: raw.router, data, value: tokenIn.isNative ? String(amountInWei) : '0', spender: raw.router },
      });
    }

    if (source === 'velodrome' && raw?.routes) {
      const iface = new ethers.Interface([
        'function swapExactETHForTokens(uint256,tuple(address from,address to,bool stable)[],address,uint256) payable returns (uint256[])',
        'function swapExactTokensForTokens(uint256,uint256,tuple(address from,address to,bool stable)[],address,uint256) returns (uint256[])',
      ]);
      const deadline = Math.floor(Date.now() / 1000) + 900;
      const minOut = (BigInt(req.body.amountOut || '0') * BigInt(10000 - Number(slippageBps))) / 10000n;
      const data = tokenIn.isNative
        ? iface.encodeFunctionData('swapExactETHForTokens', [minOut, raw.routes, wallet, deadline])
        : iface.encodeFunctionData('swapExactTokensForTokens', [BigInt(amountInWei), minOut, raw.routes, wallet, deadline]);
      return res.json({
        tx: { to: raw.router, data, value: tokenIn.isNative ? String(amountInWei) : '0', spender: raw.router },
      });
    }

    if (source === 'uniswap') {
      const tx = await uniswapBuildSwap(raw);
      return res.json({ tx });
    }

    if (source === 'oneinch') {
      const tx = await oneinchSwap({
        chainId: chain.chainId,
        src: tokenIn.isNative ? NATIVE_SENTINEL : tokenIn.address,
        dst: tokenOut.isNative ? NATIVE_SENTINEL : tokenOut.address,
        amountAtomic: String(amountInWei),
        from: wallet,
        slippageBps: Number(slippageBps),
      });
      return res.json({ tx });
    }

    return res.status(400).json({ error: `Unsupported swap builder for ${source}` });
  } catch (e) {
    res.status(502).json({ error: String(e?.message || e).slice(0, 200) });
  }
});

/* ==================== Bridge Routes (NEAR, Stargate, Relay, Aori) ==================== */

app.get('/api/bridge/health', async (req, res) => {
  try {
    res.json(await bridgeHealth({ force: req.query.refresh === '1' }));
  } catch (e) {
    res.status(502).json({ error: String(e.message).slice(0, 200) });
  }
});

app.get('/api/near/tokens', async (req, res) => {
  try {
    const chainId = Number(req.query.chainId);
    if (!NEAR_CHAINS[chainId]) return res.status(400).json({ error: 'chain not supported by NEAR Intents' });
    res.json({ tokens: await bridgeTokens(chainId) });
  } catch (e) {
    res.status(502).json({ error: String(e.message).slice(0, 200) });
  }
});

function validateNearBody(b) {
  const { fromChainId, toChainId, fromToken, toToken, amountAtomic, wallet, slippageBps } = b || {};
  if (!NEAR_CHAINS[Number(fromChainId)]) return 'bad fromChainId';
  if (!NEAR_CHAINS[Number(toChainId)]) return 'bad toChainId';
  if (Number(fromChainId) === Number(toChainId)) return 'from/to chains must differ';
  if (!fromToken || !toToken) return 'missing tokens';
  if (!/^\d{1,40}$/.test(String(amountAtomic))) return 'bad amountAtomic';
  if (!/^0x[0-9a-fA-F]{40}$/.test(String(wallet || ''))) return 'bad wallet';
  const slip = slippageBps == null ? 100 : Number(slippageBps);
  if (!Number.isInteger(slip) || slip < 1 || slip > 5000) return 'bad slippageBps';
  return null;
}

app.post('/api/near/quote', async (req, res) => {
  try {
    const err = validateNearBody(req.body);
    if (err) return res.status(400).json({ error: err });
    const { fromChainId, toChainId, fromToken, toToken, amountAtomic, wallet, slippageBps } = req.body;
    const [o, d] = await Promise.all([resolveAsset(fromChainId, fromToken), resolveAsset(toChainId, toToken)]);
    const quote = await dryQuote({
      originAsset: o.assetId,
      destinationAsset: d.assetId,
      amount: String(amountAtomic),
      refundTo: wallet,
      recipient: wallet,
      slippageBps: slippageBps == null ? 100 : Number(slippageBps),
    });
    res.json({ quote, originAsset: o.assetId, destinationAsset: d.assetId });
  } catch (e) {
    res.status(502).json({ error: String(e.message).slice(0, 200) });
  }
});

app.post('/api/near/intent', async (req, res) => {
  try {
    const err = validateNearBody(req.body);
    if (err) return res.status(400).json({ error: err });
    const { fromChainId, toChainId, fromToken, toToken, amountAtomic, wallet, slippageBps } = req.body;
    const [o, d] = await Promise.all([resolveAsset(fromChainId, fromToken), resolveAsset(toChainId, toToken)]);
    const quote = await wetQuote({
      originAsset: o.assetId,
      destinationAsset: d.assetId,
      amount: String(amountAtomic),
      refundTo: wallet,
      recipient: wallet,
      slippageBps: slippageBps == null ? 100 : Number(slippageBps),
    });
    res.json({ quote });
  } catch (e) {
    res.status(502).json({ error: String(e.message).slice(0, 200) });
  }
});

app.post('/api/near/deposit-submit', async (req, res) => {
  try {
    const { depositAddress, txHash } = req.body || {};
    res.json({ ok: true, r: await submitDeposit({ depositAddress, txHash }) });
  } catch (e) {
    res.status(502).json({ error: String(e.message).slice(0, 200) });
  }
});

app.get('/api/near/status', async (req, res) => {
  try {
    res.json(await getStatus(String(req.query.depositAddress || '')));
  } catch (e) {
    res.status(502).json({ error: String(e.message).slice(0, 200) });
  }
});

app.get('/api/stargate/tokens', (req, res) => {
  const chainId = Number(req.query.chainId);
  if (!STARGATE_CHAINS.includes(chainId)) return res.status(400).json({ error: 'chain not supported by Stargate' });
  res.json({ tokens: stargateTokens(chainId), chains: STARGATE_CHAINS });
});

app.post('/api/stargate/quote', async (req, res) => {
  try {
    const { fromChainId, toChainId, tokenRef, amountAtomic, recipient } = req.body || {};
    if (!STARGATE_CHAINS.includes(Number(fromChainId))) return res.status(400).json({ error: 'bad fromChainId' });
    if (!STARGATE_CHAINS.includes(Number(toChainId))) return res.status(400).json({ error: 'bad toChainId' });
    if (Number(fromChainId) === Number(toChainId)) return res.status(400).json({ error: 'from/to chains must differ' });
    if (!/^\d{1,40}$/.test(String(amountAtomic))) return res.status(400).json({ error: 'bad amountAtomic' });
    if (!/^0x[0-9a-fA-F]{40}$/.test(String(recipient || ''))) return res.status(400).json({ error: 'bad recipient' });
    res.json({ quote: await stargateQuote({ fromChainId, toChainId, tokenRef, amountAtomic, recipient }) });
  } catch (e) {
    res.status(502).json({ error: String(e.message).slice(0, 200) });
  }
});

app.post('/api/stargate/build-tx', (req, res) => {
  try {
    const { quote, refundAddress } = req.body || {};
    if (!quote?.pool || !quote?.sendParam) return res.status(400).json({ error: 'bad quote' });
    if (!/^0x[0-9a-fA-F]{40}$/.test(String(refundAddress || ''))) return res.status(400).json({ error: 'bad refundAddress' });
    res.json({ tx: stargateBuildTx(quote, refundAddress) });
  } catch (e) {
    res.status(502).json({ error: String(e.message).slice(0, 200) });
  }
});

app.get('/api/relay/tokens', async (req, res) => {
  try {
    const chainId = Number(req.query.chainId);
    if (!RELAY_CHAINS.includes(chainId)) return res.status(400).json({ error: 'unsupported chainId' });
    res.json({ tokens: await relayTokens(chainId) });
  } catch (e) {
    res.status(502).json({ error: String(e.message).slice(0, 200) });
  }
});

app.post('/api/relay/quote', async (req, res) => {
  try {
    const { fromChainId, toChainId, fromToken, toToken, amountAtomic, wallet } = req.body || {};
    if (!RELAY_CHAINS.includes(Number(fromChainId))) return res.status(400).json({ error: 'bad fromChainId' });
    if (!RELAY_CHAINS.includes(Number(toChainId))) return res.status(400).json({ error: 'bad toChainId' });
    if (Number(fromChainId) === Number(toChainId)) return res.status(400).json({ error: 'from/to chains must differ' });
    res.json({ quote: await relayQuote({ fromChainId, toChainId, fromToken, toToken, amountAtomic, wallet }) });
  } catch (e) {
    res.status(502).json({ error: String(e.message).slice(0, 200) });
  }
});

app.get('/api/relay/status', async (req, res) => {
  try {
    const requestId = String(req.query.requestId || '');
    if (!/^0x[0-9a-fA-F]{64}$/.test(requestId)) return res.status(400).json({ error: 'bad requestId' });
    res.json(await relayStatus(requestId));
  } catch (e) {
    res.status(502).json({ error: String(e.message).slice(0, 200) });
  }
});

app.get('/api/aori/tokens', async (req, res) => {
  try {
    const chainKey = String(req.query.chainKey || '').toLowerCase();
    res.json({ tokens: await aoriTokens(chainKey) });
  } catch (e) {
    res.status(502).json({ error: String(e.message).slice(0, 200) });
  }
});

app.post('/api/aori/quote', async (req, res) => {
  try {
    const { fromChainKey, toChainKey, fromToken, toToken, amountAtomic, wallet } = req.body || {};
    res.json(await aoriQuote({ fromChainKey, toChainKey, fromToken, toToken, amountAtomic, wallet }));
  } catch (e) {
    res.status(502).json({ error: String(e.message).slice(0, 200) });
  }
});

app.post('/api/aori/sign-data', async (req, res) => {
  try {
    const { order, fromChainKey } = req.body || {};
    res.json(await aoriSignData(order, String(fromChainKey || '').toLowerCase()));
  } catch (e) {
    res.status(502).json({ error: String(e.message).slice(0, 200) });
  }
});

app.post('/api/aori/swap', async (req, res) => {
  try {
    const { orderHash, signature } = req.body || {};
    res.json(await aoriSubmit({ orderHash, signature }));
  } catch (e) {
    res.status(502).json({ error: String(e.message).slice(0, 200) });
  }
});

app.get('/api/aori/status', async (req, res) => {
  try {
    res.json(await aoriStatus(String(req.query.orderHash || '')));
  } catch (e) {
    res.status(502).json({ error: String(e.message).slice(0, 200) });
  }
});

/* ==================== Bushido Dojo, Virtues, Macro & Intel ==================== */

app.get('/api/dojo', async (req, res) => {
  try {
    const trader = String(req.query.trader || '');
    if (!/^0x[0-9a-fA-F]{40}$/.test(trader)) return res.status(400).json({ error: 'bad trader address' });
    const [dojo, monWei] = await Promise.all([loadDojo(trader), loadMonBalance(trader)]);
    res.json({
      trader,
      hasPass: dojo.hasPass,
      hasBasePass: dojo.hasBasePass,
      feeWei: dojo.fee?.toString() || '0',
      baseFeeWei: dojo.baseFee?.toString() || null,
      warrior: dojo.warrior,
      monWei: monWei !== null ? monWei.toString() : null,
      contracts: DOJO,
    });
  } catch (e) {
    res.status(502).json({ error: String(e.message).slice(0, 200) });
  }
});

app.get('/api/bushido/virtues', async (req, res) => {
  try {
    const trader = String(req.query.trader || '');
    if (!/^0x[0-9a-fA-F]{40}$/.test(trader)) return res.status(400).json({ error: 'bad trader' });
    const { scores, source } = await getVirtueScores(trader);
    res.json({ virtues: virtueMeta().map((m) => ({ ...m, score: scores[m.id] ?? null })), source });
  } catch (e) {
    res.status(502).json({ error: String(e.message).slice(0, 200) });
  }
});

app.get('/api/bushido/strategies', (_req, res) => {
  res.json({ strategies: listStrategies() });
});

app.post('/api/bushido/signal', async (req, res) => {
  try {
    const { prices, trader } = req.body || {};
    const strategy = String(req.body?.strategy || 'seykota').toLowerCase();
    if (!STRATEGY_IDS.includes(strategy)) {
      return res.status(400).json({ error: `unknown strategy (one of: ${STRATEGY_IDS.join(', ')})` });
    }
    const needsPrices = strategy !== 'druckenmiller';
    let scores = null;
    if (trader && /^0x[0-9a-fA-F]{40}$/.test(trader)) {
      ({ scores } = await getVirtueScores(trader));
    }
    const market = needsPrices ? null : await getMarket().catch(() => null);
    const signal = strategySignal(strategy, { prices: needsPrices ? (prices || []).map(Number) : [], market }, scores);
    res.json({ strategy, signal });
  } catch (e) {
    res.status(502).json({ error: String(e.message).slice(0, 200) });
  }
});

app.get('/api/bushido/dashboard', async (req, res) => {
  try {
    const trader = String(req.query.trader || '');
    const validTrader = /^0x[0-9a-fA-F]{40}$/.test(trader) ? trader : ZERO_ADDR;
    let feeds = {};
    let market = null;
    const [closes, m] = await Promise.allSettled([getEthCloses(), getMarket()]);
    if (closes.status === 'fulfilled') feeds = { 'ETH-USD': closes.value };
    if (m.status === 'fulfilled') market = m.value;
    res.json(await dashboardData(validTrader, feeds, market));
  } catch (e) {
    res.status(502).json({ error: String(e.message).slice(0, 200) });
  }
});

app.get('/api/macro', async (req, res) => {
  try {
    const trader = String(req.query.trader || '');
    res.json(await macroFeed(/^0x[0-9a-fA-F]{40}$/.test(trader) ? trader : null));
  } catch (e) {
    res.status(502).json({ error: String(e.message).slice(0, 200) });
  }
});

app.post('/api/intel/ask', async (req, res) => {
  const query = String(req.body?.query || '').trim().slice(0, 300);
  if (!query) return res.status(400).json({ error: 'missing query' });
  const live = await intel.answer(query).catch(() => null);
  if (live) return res.json(live);
  res.json(unsupportedAnswer());
});

/* ==================== Agent (ERC-8004), Merkl, Faucet, Tokens ==================== */

app.get('/api/agent/job', agent.info);
app.post('/api/agent/job', agent.job);
const a2a = a2aRoutes(agentConfig(process.env));
app.get('/.well-known/agent-card.json', a2a.card);
app.post(A2A_PATH, a2a.rpc);
const mcp = mcpRoutes(agentConfig(process.env));
app.post(MCP_PATH, mcp.post);
app.get(MCP_PATH, mcp.get);
app.get('/.well-known/agent-registration.json', agent.card);

app.get('/api/zerox/quote', createZeroxProxy());
app.all('/api/fusion/{*rest}', createFusionRelay({ getToken: oneinchAuthToken }));
app.get('/api/perks/status', perks.routes.status);
app.post('/api/perks/claim', perks.routes.claim);
app.get('/api/warriors', warriorsRoster.route);
app.get('/api/faucet/status', faucetHandlers.status);
app.post('/api/faucet/claim', faucetHandlers.claim);

app.post('/api/ops/log', async (req, res) => {
  const e = await logOps(req.body || {});
  res.json({ ok: true, escalated: e.escalated });
});
app.get('/api/ops/log', (_req, res) => res.json({ entries: recentOps(50), email: opsConfigured() }));

app.get('/api/merkl/rewards', async (req, res) => {
  try {
    const { address, chainId } = req.query || {};
    if (!address || !/^0x[0-9a-fA-F]{40}$/.test(address)) return res.status(400).json({ error: 'bad address' });
    res.json(await merklRewards(address, chainId));
  } catch (e) {
    res.status(502).json({ error: String(e.message).slice(0, 200) });
  }
});

app.get('/api/merkl/claim-data', async (req, res) => {
  try {
    const { address, chainId } = req.query || {};
    if (!address || !/^0x[0-9a-fA-F]{40}$/.test(address) || !chainId) {
      return res.status(400).json({ error: 'missing params' });
    }
    res.json(await merklClaimData(address, chainId));
  } catch (e) {
    res.status(502).json({ error: String(e.message).slice(0, 200) });
  }
});

app.get('/api/merkl/opportunities', async (req, res) => {
  try {
    res.json(await merklOpportunities({ chainId: req.query.chainId, items: req.query.items }));
  } catch (e) {
    res.status(502).json({ error: String(e.message).slice(0, 200) });
  }
});

app.get('/api/tokens', (req, res) => {
  const chainId = parseInt(req.query.chainId, 10);
  if (!chainId) return res.status(400).json({ error: 'chainId required' });
  const q = String(req.query.q || '').slice(0, 80);
  const limit = Math.min(parseInt(req.query.limit, 10) || 50, 200);
  res.json(searchTokens(chainId, q, limit));
});

app.get('/api/tokens/address', (req, res) => {
  const chainId = parseInt(req.query.chainId, 10);
  const address = String(req.query.address || '');
  if (!chainId || !address) return res.status(400).json({ error: 'chainId and address required' });
  const tok = tokenByAddress(chainId, address);
  if (!tok) return res.status(404).json({ error: 'not found' });
  res.json(tok);
});

app.get('/api/tokens/chains', (_req, res) => {
  res.json(chainSummary());
});

/* ==================== Custom Token & Liquidity Pool APIs ==================== */

const GECKO_NETWORK = {
  base: 'base',
  monad: 'monad',
  optimism: 'optimism',
  ethereum: 'eth',
  arbitrum: 'arbitrum',
  ink: 'ink',
  unichain: 'unichain',
  bsc: 'bsc',
  avalanche: 'avax',
};

// Standard V2 / Solidly AMM Routers & Factories for live LP reads and non-custodial tx building
const LIQUIDITY_AMM = {
  base: {
    name: 'Aerodrome V2',
    kind: 'solidly',
    router: '0xcF77a3Ba9A5CA399B7c97c74d54e5b1Beb874E43',
    factory: '0x420DD381b31aEf6683db6B902084cB0FFECe40Da',
  },
  optimism: {
    name: 'Velodrome V2',
    kind: 'solidly',
    router: '0xa062aE8A9c5e11aaA026fc2670B0D65cCc8B2858',
    factory: '0xF1046053aa5682b4F9a81b5481394DA16BE5FF5a',
  },
  ink: {
    name: 'Velodrome Superchain',
    kind: 'solidly',
    router: '0x3a63171DD9BebF4D07BC782FECC7eb0b890C2A45',
    factory: '0x718E46d0962A66942E233760a8bd6038Ce54EdCD',
  },
  ethereum: {
    name: 'Uniswap V2',
    kind: 'univ2',
    router: '0x7a250d5630B4cF539739dF2C5dAcb4c659F2488D',
    factory: '0x5C69bEe701ef814a2B6a3EDD4B1652CB9cc5aA6f',
  },
  arbitrum: {
    name: 'Uniswap V2 (Arbitrum)',
    kind: 'univ2',
    router: '0x4752ba5DBc23f44D87826276BF6Fd6b1C372aD24',
    factory: '0xf1D7CC64Fb4452F05c498126312eBE29f30Fbcf9',
  },
  bsc: {
    name: 'PancakeSwap V2',
    kind: 'univ2',
    router: '0x10ED43C718714eb63d5aA57B78B54704E256024E',
    factory: '0xcA143Ce32Fe78f1f7019d7d551a6402fC5350c73',
  },
  avalanche: {
    name: 'Trader Joe V1 / Pangolin',
    kind: 'univ2',
    router: '0x60aE616a2155Ee3d9A68541Ba4544862310933d4',
    factory: '0x9Ad6C38BE94206cA50bb0d90783181662f0Cfa10',
  },
  monad: {
    name: 'Uniswap V2 (Monad)',
    kind: 'univ2',
    router: '0x4B2ab38DBF28D31D467aA8993f6c2585981D6804',
    factory: '0x182a927119d56008d921126764bf884221b10f59',
  },
  unichain: {
    name: 'Uniswap V2 (Unichain)',
    kind: 'univ2',
    router: '0x284F11109359a7213D6C3A41B696cD78a2936b64',
    factory: '0x1f98400000000000000000000000000000000002',
  },
};

const ERC20_META_ABI = [
  'function name() view returns (string)',
  'function symbol() view returns (string)',
  'function decimals() view returns (uint8)',
  'function totalSupply() view returns (uint256)',
];
const ERC20_BYTES32_ABI = [
  'function name() view returns (bytes32)',
  'function symbol() view returns (bytes32)',
];

function decodeBytes32(hex) {
  try {
    return ethers.decodeBytes32String(hex).replace(/\0/g, '').trim();
  } catch {
    return '';
  }
}

app.get('/api/liquidity/token', async (req, res) => {
  try {
    const chainKey = String(req.query.chainKey || 'base');
    const rawAddr = String(req.query.address || '').trim();
    const chain = CHAINS[chainKey];
    if (!chain) return res.status(400).json({ error: `Unknown chain: ${chainKey}` });
    if (!ethers.isAddress(rawAddr)) return res.status(400).json({ error: 'Enter a valid 0x ERC-20 contract address' });

    const address = ethers.getAddress(rawAddr);
    const knownInChain = chain.tokens.find((t) => t.address.toLowerCase() === address.toLowerCase() && !t.isNative);
    const knownInList = tokenByAddress(chain.chainId, address);

    const rp = await getRpcProvider(chain);
    try {
      const code = await withTimeout(rp.getCode(address), 6000, 'getCode');
      if (!code || code === '0x') {
        return res.status(404).json({ error: `No smart contract deployed at ${address} on ${chain.label}` });
      }
      const erc = new ethers.Contract(address, ERC20_META_ABI, rp);
      const ercB32 = new ethers.Contract(address, ERC20_BYTES32_ABI, rp);

      const [nameR, symR, decR, supR] = await Promise.allSettled([
        erc.name(),
        erc.symbol(),
        erc.decimals(),
        erc.totalSupply(),
      ]);

      let name = nameR.status === 'fulfilled' ? String(nameR.value).trim() : '';
      let symbol = symR.status === 'fulfilled' ? String(symR.value).trim() : '';
      if (!name) {
        try {
          name = decodeBytes32(await ercB32.name());
        } catch {
          name = knownInList?.name || 'Custom ERC-20';
        }
      }
      if (!symbol) {
        try {
          symbol = decodeBytes32(await ercB32.symbol());
        } catch {
          symbol = knownInChain?.symbol || knownInList?.symbol || 'TOKEN';
        }
      }
      const decimals =
        decR.status === 'fulfilled'
          ? Number(decR.value)
          : knownInChain?.decimals ?? knownInList?.decimals ?? 18;
      const totalSupply = supR.status === 'fulfilled' ? supR.value.toString() : null;

      res.json({
        chainKey,
        chainId: chain.chainId,
        address,
        name: name.slice(0, 64),
        symbol: symbol.slice(0, 24),
        decimals,
        totalSupply,
        verified: Boolean(knownInChain || knownInList),
        isCustom: !knownInChain,
        explorerUrl: `${chain.explorer}/token/${address}`,
      });
    } finally {
      rp.destroy?.();
    }
  } catch (e) {
    res.status(502).json({ error: String(e?.shortMessage || e?.message || e).slice(0, 180) });
  }
});

app.get('/api/liquidity/pool', async (req, res) => {
  try {
    const chainKey = String(req.query.chainKey || 'base');
    const tokenA = String(req.query.tokenA || '').trim();
    const tokenB = String(req.query.tokenB || '').trim();
    const stable = String(req.query.stable || 'false') === 'true';
    const wallet = String(req.query.wallet || '').trim();
    const chain = CHAINS[chainKey];
    if (!chain) return res.status(400).json({ error: `Unknown chain: ${chainKey}` });
    if (!ethers.isAddress(tokenA) || !ethers.isAddress(tokenB)) {
      return res.status(400).json({ error: 'Valid tokenA and tokenB addresses required' });
    }
    const addrA = ethers.getAddress(tokenA);
    const addrB = ethers.getAddress(tokenB);
    const amm = LIQUIDITY_AMM[chainKey] || LIQUIDITY_AMM.ethereum;

    let onChainPool = {
      exists: false,
      pairAddress: null,
      reserveA: '0',
      reserveB: '0',
      totalSupply: '0',
      userLpBalance: '0',
      ammName: amm.name,
      ammKind: amm.kind,
      router: amm.router,
      factory: amm.factory,
      stable: amm.kind === 'solidly' ? stable : false,
    };

    const readFactory = async () => {
      const rp = await getRpcProvider(chain);
      try {
        let pairAddr = ethers.ZeroAddress;
        if (amm.kind === 'solidly') {
          const fac = new ethers.Contract(
            amm.factory,
            ['function getPool(address,address,bool) view returns (address)'],
            rp,
          );
          pairAddr = await withTimeout(fac.getPool(addrA, addrB, stable), 5500, 'getPool');
        } else {
          const fac = new ethers.Contract(
            amm.factory,
            ['function getPair(address,address) view returns (address)'],
            rp,
          );
          pairAddr = await withTimeout(fac.getPair(addrA, addrB), 5500, 'getPair');
        }

        if (pairAddr && pairAddr !== ethers.ZeroAddress) {
          const pairAbi = [
            'function token0() view returns (address)',
            'function getReserves() view returns (uint112,uint112,uint32)',
            'function totalSupply() view returns (uint256)',
            'function balanceOf(address) view returns (uint256)',
          ];
          const pair = new ethers.Contract(pairAddr, pairAbi, rp);
          const calls = [pair.token0(), pair.getReserves(), pair.totalSupply()];
          if (ethers.isAddress(wallet)) calls.push(pair.balanceOf(wallet));
          const [t0, reserves, sup, userBal] = await Promise.all(calls);
          const aIs0 = t0.toLowerCase() === addrA.toLowerCase();
          onChainPool = {
            ...onChainPool,
            exists: true,
            pairAddress: pairAddr,
            reserveA: (aIs0 ? reserves[0] : reserves[1]).toString(),
            reserveB: (aIs0 ? reserves[1] : reserves[0]).toString(),
            totalSupply: sup.toString(),
            userLpBalance: userBal ? userBal.toString() : '0',
            explorerUrl: `${chain.explorer}/address/${pairAddr}`,
          };
        }
      } catch {
        /* fallback to GeckoTerminal pool discovery */
      } finally {
        rp.destroy?.();
      }
    };

    const readGeckoPools = async () => {
      const net = GECKO_NETWORK[chainKey];
      if (!net) return [];
      const target = addrB.toLowerCase();
      try {
        const r = await fetch(`https://api.geckoterminal.com/api/v2/networks/${net}/tokens/${target}/pools?page=1`, {
          headers: { Accept: 'application/json' },
          signal: AbortSignal.timeout(7000),
        });
        if (!r.ok) return [];
        const j = await r.json();
        return (j.data || []).slice(0, 8).map((p) => ({
          id: p.id,
          name: p.attributes?.name || 'Pool',
          address: p.attributes?.address || '',
          dex: p.relationships?.dex?.data?.id || 'DEX',
          reserveUsd: Number(p.attributes?.reserve_in_usd || 0),
          volume24hUsd: Number(p.attributes?.volume_usd?.h24 || 0),
          priceUsd: Number(p.attributes?.base_token_price_usd || 0),
          priceChange24h: Number(p.attributes?.price_change_percentage?.h24 || 0),
          explorerUrl: p.attributes?.address ? `${chain.explorer}/address/${p.attributes.address}` : null,
        }));
      } catch {
        return [];
      }
    };

    const [, discoveredPools] = await Promise.all([readFactory(), readGeckoPools()]);

    res.json({
      chainKey,
      chainId: chain.chainId,
      amm,
      pool: onChainPool,
      discoveredPools,
    });
  } catch (e) {
    res.status(502).json({ error: String(e?.message || e).slice(0, 200) });
  }
});

app.post('/api/liquidity/build', (req, res) => {
  try {
    const {
      action = 'add',
      chainKey = 'base',
      tokenA,
      tokenB,
      amountAWei,
      amountBWei,
      liquidityWei,
      stable = false,
      slippageBps = 50,
      wallet,
      pairAddress,
    } = req.body || {};

    const chain = CHAINS[chainKey];
    if (!chain) return res.status(400).json({ error: `Unknown chain: ${chainKey}` });
    if (!ethers.isAddress(wallet)) return res.status(400).json({ error: 'Connect a wallet to build liquidity transaction' });
    if (!tokenA?.address || !tokenB?.address) return res.status(400).json({ error: 'Missing token pair' });

    const slip = Math.max(5, Math.min(100, Number(slippageBps) || 50));
    const amm = LIQUIDITY_AMM[chainKey] || LIQUIDITY_AMM.ethereum;
    const deadline = BigInt(Math.floor(Date.now() / 1000) + 1200);
    const recipient = ethers.getAddress(wallet);

    if (action === 'add') {
      if (!/^[1-9]\d{0,39}$/.test(String(amountAWei || '')) || !/^[1-9]\d{0,39}$/.test(String(amountBWei || ''))) {
        return res.status(400).json({ error: 'Enter valid deposit amounts for both tokens' });
      }
      const amtA = BigInt(amountAWei);
      const amtB = BigInt(amountBWei);
      const minA = (amtA * BigInt(10000 - slip)) / 10000n;
      const minB = (amtB * BigInt(10000 - slip)) / 10000n;

      const aNative = Boolean(tokenA.isNative);
      const bNative = Boolean(tokenB.isNative);

      if (amm.kind === 'solidly') {
        const iface = new ethers.Interface([
          'function addLiquidity(address tokenA, address tokenB, bool stable, uint256 amountADesired, uint256 amountBDesired, uint256 amountAMin, uint256 amountBMin, address to, uint256 deadline) returns (uint256, uint256, uint256)',
          'function addLiquidityETH(address token, bool stable, uint256 amountTokenDesired, uint256 amountTokenMin, uint256 amountETHMin, address to, uint256 deadline) payable returns (uint256, uint256, uint256)',
        ]);
        if (aNative || bNative) {
          const erc = aNative ? tokenB : tokenA;
          const ercAmt = aNative ? amtB : amtA;
          const ercMin = aNative ? minB : minA;
          const ethAmt = aNative ? amtA : amtB;
          const ethMin = aNative ? minA : minB;
          const data = iface.encodeFunctionData('addLiquidityETH', [
            ethers.getAddress(erc.address),
            Boolean(stable),
            ercAmt,
            ercMin,
            ethMin,
            recipient,
            deadline,
          ]);
          return res.json({
            ammName: amm.name,
            tx: { to: amm.router, data, value: ethAmt.toString(), spender: amm.router },
            approvals: [{ address: ethers.getAddress(erc.address), symbol: erc.symbol, amount: ercAmt.toString(), spender: amm.router }],
            minA: minA.toString(),
            minB: minB.toString(),
          });
        }
        const data = iface.encodeFunctionData('addLiquidity', [
          ethers.getAddress(tokenA.address),
          ethers.getAddress(tokenB.address),
          Boolean(stable),
          amtA,
          amtB,
          minA,
          minB,
          recipient,
          deadline,
        ]);
        return res.json({
          ammName: amm.name,
          tx: { to: amm.router, data, value: '0', spender: amm.router },
          approvals: [
            { address: ethers.getAddress(tokenA.address), symbol: tokenA.symbol, amount: amtA.toString(), spender: amm.router },
            { address: ethers.getAddress(tokenB.address), symbol: tokenB.symbol, amount: amtB.toString(), spender: amm.router },
          ],
          minA: minA.toString(),
          minB: minB.toString(),
        });
      }

      // Uniswap V2 compatible router
      const iface = new ethers.Interface([
        'function addLiquidity(address tokenA, address tokenB, uint256 amountADesired, uint256 amountBDesired, uint256 amountAMin, uint256 amountBMin, address to, uint256 deadline) returns (uint256, uint256, uint256)',
        'function addLiquidityETH(address token, uint256 amountTokenDesired, uint256 amountTokenMin, uint256 amountETHMin, address to, uint256 deadline) payable returns (uint256, uint256, uint256)',
      ]);
      if (aNative || bNative) {
        const erc = aNative ? tokenB : tokenA;
        const ercAmt = aNative ? amtB : amtA;
        const ercMin = aNative ? minB : minA;
        const ethAmt = aNative ? amtA : amtB;
        const ethMin = aNative ? minA : minB;
        const data = iface.encodeFunctionData('addLiquidityETH', [
          ethers.getAddress(erc.address),
          ercAmt,
          ercMin,
          ethMin,
          recipient,
          deadline,
        ]);
        return res.json({
          ammName: amm.name,
          tx: { to: amm.router, data, value: ethAmt.toString(), spender: amm.router },
          approvals: [{ address: ethers.getAddress(erc.address), symbol: erc.symbol, amount: ercAmt.toString(), spender: amm.router }],
          minA: minA.toString(),
          minB: minB.toString(),
        });
      }
      const data = iface.encodeFunctionData('addLiquidity', [
        ethers.getAddress(tokenA.address),
        ethers.getAddress(tokenB.address),
        amtA,
        amtB,
        minA,
        minB,
        recipient,
        deadline,
      ]);
      return res.json({
        ammName: amm.name,
        tx: { to: amm.router, data, value: '0', spender: amm.router },
        approvals: [
          { address: ethers.getAddress(tokenA.address), symbol: tokenA.symbol, amount: amtA.toString(), spender: amm.router },
          { address: ethers.getAddress(tokenB.address), symbol: tokenB.symbol, amount: amtB.toString(), spender: amm.router },
        ],
        minA: minA.toString(),
        minB: minB.toString(),
      });
    }

    if (action === 'remove') {
      if (!/^[1-9]\d{0,39}$/.test(String(liquidityWei || ''))) {
        return res.status(400).json({ error: 'Enter valid LP token amount to remove' });
      }
      const lpAmt = BigInt(liquidityWei);
      const minA = (BigInt(amountAWei || '0') * BigInt(10000 - slip)) / 10000n;
      const minB = (BigInt(amountBWei || '0') * BigInt(10000 - slip)) / 10000n;
      const aNative = Boolean(tokenA.isNative);
      const bNative = Boolean(tokenB.isNative);

      const approvals = ethers.isAddress(pairAddress)
        ? [{ address: ethers.getAddress(pairAddress), symbol: 'LP', amount: lpAmt.toString(), spender: amm.router }]
        : [];

      if (amm.kind === 'solidly') {
        const iface = new ethers.Interface([
          'function removeLiquidity(address tokenA, address tokenB, bool stable, uint256 liquidity, uint256 amountAMin, uint256 amountBMin, address to, uint256 deadline) returns (uint256, uint256)',
          'function removeLiquidityETH(address token, bool stable, uint256 liquidity, uint256 amountTokenMin, uint256 amountETHMin, address to, uint256 deadline) returns (uint256, uint256)',
        ]);
        const data =
          aNative || bNative
            ? iface.encodeFunctionData('removeLiquidityETH', [
                ethers.getAddress((aNative ? tokenB : tokenA).address),
                Boolean(stable),
                lpAmt,
                aNative ? minB : minA,
                aNative ? minA : minB,
                recipient,
                deadline,
              ])
            : iface.encodeFunctionData('removeLiquidity', [
                ethers.getAddress(tokenA.address),
                ethers.getAddress(tokenB.address),
                Boolean(stable),
                lpAmt,
                minA,
                minB,
                recipient,
                deadline,
              ]);
        return res.json({
          ammName: amm.name,
          tx: { to: amm.router, data, value: '0', spender: amm.router },
          approvals,
          minA: minA.toString(),
          minB: minB.toString(),
        });
      }

      const iface = new ethers.Interface([
        'function removeLiquidity(address tokenA, address tokenB, uint256 liquidity, uint256 amountAMin, uint256 amountBMin, address to, uint256 deadline) returns (uint256, uint256)',
        'function removeLiquidityETH(address token, uint256 liquidity, uint256 amountTokenMin, uint256 amountETHMin, address to, uint256 deadline) returns (uint256, uint256)',
      ]);
      const data =
        aNative || bNative
          ? iface.encodeFunctionData('removeLiquidityETH', [
              ethers.getAddress((aNative ? tokenB : tokenA).address),
              lpAmt,
              aNative ? minB : minA,
              aNative ? minA : minB,
              recipient,
              deadline,
            ])
          : iface.encodeFunctionData('removeLiquidity', [
              ethers.getAddress(tokenA.address),
              ethers.getAddress(tokenB.address),
              lpAmt,
              minA,
              minB,
              recipient,
              deadline,
            ]);
      return res.json({
        ammName: amm.name,
        tx: { to: amm.router, data, value: '0', spender: amm.router },
        approvals,
        minA: minA.toString(),
        minB: minB.toString(),
      });
    }

    return res.status(400).json({ error: `Unsupported action: ${action}` });
  } catch (e) {
    res.status(502).json({ error: String(e?.message || e).slice(0, 200) });
  }
});

/* ==================== Static SPA Serving ==================== */

const distDir = path.join(__dirname, 'dist');
if (fs.existsSync(distDir)) {
  app.use(express.static(distDir));
  app.get('/{*splat}', (_req, res) => res.sendFile(path.join(distDir, 'index.html')));
}

app.listen(PORT, HOST, () => {
  console.log(`Bushido DEX server listening at http://localhost:${PORT}`);
  getMarket().catch(() => {});
});

export default app;
