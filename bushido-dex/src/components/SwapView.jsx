import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import {
  ArrowUpDown,
  ChevronDown,
  RefreshCw,
  ShieldCheck,
  AlertTriangle,
  CheckCircle2,
  XCircle,
  KeyRound,
  ExternalLink,
  SlidersHorizontal,
  Sparkles,
  Layers,
} from 'lucide-react';
import { CHAINS, SOURCE_META } from '../dex/chains.js';
import { FEE_BPS, FEE_ENABLED } from '../dex/fee.js';
import { fmtUnits, fmtUsd, parseTokenAmount, tokenHue } from '../lib/format.js';
import { fetchJson } from '../lib/api.js';
import {
  readTokenAllowance,
  readTokenBalance,
  sendApprovalTx,
  sendWalletTx,
  simulateTxOnRpc,
  switchWalletChain,
} from '../lib/wallet.js';
import TokenDialog from './TokenDialog.jsx';

const CHAIN_LIST = Object.values(CHAINS);
const SLIPPAGE_PRESETS = [
  { label: '0.1%', bps: 10 },
  { label: '0.5%', bps: 50 },
  { label: '1.0%', bps: 100 },
];

export default function SwapView({
  wallet,
  chainKey,
  onChainChange,
  slippageBps,
  onSlippageChange,
  customTokens,
  onImportCustomToken,
  serverKeys,
  prefill,
  onClearPrefill,
  onOpenConnect,
  onOpenDrawer,
}) {
  const chain = CHAINS[chainKey];
  const chainCustomTokens = customTokens?.[chainKey] || [];
  const allTokens = useMemo(() => {
    const merged = [...chainCustomTokens, ...chain.tokens];
    const seen = new Set();
    return merged.filter((t) => {
      const k = `${t.symbol}:${t.address.toLowerCase()}`;
      if (seen.has(k)) return false;
      seen.add(k);
      return true;
    });
  }, [chain.tokens, chainCustomTokens]);

  const [fromSymbol, setFromSymbol] = useState(chain.tokens[0].symbol);
  const [toSymbol, setToSymbol] = useState(chain.tokens[1]?.symbol || chain.tokens[0].symbol);
  const [fromAmount, setFromAmount] = useState('0.01');
  const [disabledSources, setDisabledSources] = useState(() => new Set());
  const [pickerSide, setPickerSide] = useState(null);

  const [quoteState, setQuoteState] = useState({ loading: false, error: '', data: null });
  const [selectedSource, setSelectedSource] = useState(null);
  const [balances, setBalances] = useState({ from: null, to: null });
  const [allowance, setAllowance] = useState(null);
  const [txState, setTxState] = useState({ stage: 'idle', message: '', hash: '', tone: '' });

  const reqSeqRef = useRef(0);

  // Sync default pair when global chain changes
  useEffect(() => {
    const nextChain = CHAINS[chainKey];
    setFromSymbol(nextChain.tokens[0].symbol);
    setToSymbol(nextChain.tokens[1]?.symbol || nextChain.tokens[0].symbol);
    setSelectedSource(null);
    setTxState({ stage: 'idle', message: '', hash: '', tone: '' });
  }, [chainKey]);

  const fromToken = useMemo(
    () => allTokens.find((t) => t.symbol === fromSymbol) || allTokens[0],
    [allTokens, fromSymbol],
  );
  const toToken = useMemo(
    () => allTokens.find((t) => t.symbol === toSymbol) || allTokens[1] || allTokens[0],
    [allTokens, toSymbol],
  );

  // Accept handoff from Agent tab
  useEffect(() => {
    if (!prefill) return;
    if (prefill.chainKey && CHAINS[prefill.chainKey]) onChainChange(prefill.chainKey);
    if (prefill.from) setFromSymbol(prefill.from);
    if (prefill.to) setToSymbol(prefill.to);
    if (prefill.amount) setFromAmount(String(prefill.amount));
    onClearPrefill?.();
  }, [prefill, onClearPrefill, onChainChange]);

  const flipPair = () => {
    setFromSymbol(toToken.symbol);
    setToSymbol(fromToken.symbol);
    setSelectedSource(null);
  };

  const amountWei = useMemo(
    () => parseTokenAmount(fromAmount, fromToken.decimals),
    [fromAmount, fromToken.decimals],
  );

  const isMonWmonPair =
    chainKey === 'monad' &&
    ((fromToken.symbol === 'MON' && toToken.symbol === 'WMON') ||
      (fromToken.symbol === 'WMON' && toToken.symbol === 'MON'));

  const fetchQuotes = useCallback(async () => {
    if (!amountWei || amountWei <= 0n) {
      setQuoteState({ loading: false, error: '', data: null });
      return;
    }
    if (fromToken.symbol === toToken.symbol) {
      setQuoteState({ loading: false, error: 'Pick two different tokens to swap.', data: null });
      return;
    }
    if (isMonWmonPair) {
      setQuoteState({
        loading: false,
        error: 'MON and WMON have the exact same 1:1 value. Pick a different target token to swap.',
        data: null,
      });
      return;
    }

    const enabledCount = chain.sources.filter((s) => !disabledSources.has(s)).length;
    if (enabledCount === 0) {
      setQuoteState({ loading: false, error: 'Enable at least one quote source below.', data: null });
      return;
    }

    const seq = ++reqSeqRef.current;
    setQuoteState((prev) => ({ ...prev, loading: true, error: '' }));

    try {
      const j = await fetchJson('/api/quote', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          chainKey,
          fromSymbol: fromToken.symbol,
          toSymbol: toToken.symbol,
          fromToken: fromToken.isCustom ? fromToken : undefined,
          toToken: toToken.isCustom ? toToken : undefined,
          amountInWei: amountWei.toString(),
          wallet: wallet.address || undefined,
          slippageBps,
          disabled: Array.from(disabledSources),
        }),
      });
      if (seq !== reqSeqRef.current) return;
      setQuoteState({ loading: false, error: '', data: j });
      setSelectedSource((prev) => {
        if (prev && j.good?.some((x) => x.source === prev)) return prev;
        return j.best?.source || null;
      });
    } catch (e) {
      if (seq !== reqSeqRef.current) return;
      setQuoteState({ loading: false, error: String(e?.message || e), data: null });
    }
  }, [amountWei, chainKey, chain.sources, fromToken, toToken, wallet.address, slippageBps, disabledSources, isMonWmonPair]);

  useEffect(() => {
    const t = setTimeout(fetchQuotes, 320);
    return () => clearTimeout(t);
  }, [fetchQuotes]);

  useEffect(() => {
    let cancelled = false;
    if (!wallet.address) {
      setBalances({ from: null, to: null });
      return;
    }
    Promise.allSettled([
      readTokenBalance(chainKey, fromToken, wallet.address),
      readTokenBalance(chainKey, toToken, wallet.address),
    ]).then(([f, t]) => {
      if (cancelled) return;
      setBalances({
        from: f.status === 'fulfilled' ? f.value : null,
        to: t.status === 'fulfilled' ? t.value : null,
      });
    });
    return () => {
      cancelled = true;
    };
  }, [chainKey, fromToken, toToken, wallet.address]);

  const activeQuoteRow = useMemo(() => {
    const good = quoteState.data?.good || [];
    return good.find((r) => r.source === selectedSource) || quoteState.data?.best || null;
  }, [quoteState.data, selectedSource]);

  const runnerUpRow = useMemo(() => {
    const good = quoteState.data?.good || [];
    if (good.length < 2) return null;
    return good.find((r) => r.source !== activeQuoteRow?.source) || null;
  }, [quoteState.data, activeQuoteRow]);

  useEffect(() => {
    let cancelled = false;
    if (!wallet.address || fromToken.isNative || !activeQuoteRow) {
      setAllowance(null);
      return;
    }
    const spender =
      activeQuoteRow.quote?.raw?.router ||
      activeQuoteRow.quote?.raw?.to ||
      chain.routers?.primary ||
      null;
    if (!spender) return;
    readTokenAllowance(chainKey, fromToken, wallet.address, spender)
      .then((val) => {
        if (!cancelled) setAllowance(val);
      })
      .catch(() => {
        if (!cancelled) setAllowance(null);
      });
    return () => {
      cancelled = true;
    };
  }, [wallet.address, fromToken, activeQuoteRow, chainKey, chain.routers]);

  const needsApproval = Boolean(
    wallet.address &&
      !wallet.isWatchOnly &&
      !fromToken.isNative &&
      amountWei &&
      allowance !== null &&
      allowance < amountWei,
  );

  const outputDisplay = activeQuoteRow
    ? fmtUnits(activeQuoteRow.quote.amountOut, toToken.decimals, 6)
    : '';

  const minReceived = useMemo(() => {
    if (!activeQuoteRow) return '—';
    const out = BigInt(activeQuoteRow.quote.amountOut);
    const min = (out * BigInt(10000 - slippageBps)) / 10000n;
    return `${fmtUnits(min.toString(), toToken.decimals, 6)} ${toToken.symbol}`;
  }, [activeQuoteRow, slippageBps, toToken]);

  const effectiveRate = useMemo(() => {
    if (!activeQuoteRow || !amountWei) return '—';
    const inNum = Number(fromAmount);
    const outNum = Number(activeQuoteRow.quote.amountOut) / 10 ** toToken.decimals;
    if (!inNum || !Number.isFinite(outNum)) return '—';
    const ratio = outNum / inNum;
    return `1 ${fromToken.symbol} = ${ratio >= 100 ? ratio.toFixed(2) : ratio.toPrecision(5)} ${toToken.symbol}`;
  }, [activeQuoteRow, amountWei, fromAmount, fromToken.symbol, toToken.decimals, toToken.symbol]);

  const deltaVsSecond = useMemo(() => {
    if (!activeQuoteRow || !runnerUpRow) return null;
    const a = Number(activeQuoteRow.quote.amountOut);
    const b = Number(runnerUpRow.quote.amountOut);
    if (!b || a <= b) return null;
    const pct = ((a - b) / b) * 100;
    return `+${pct.toFixed(2)}% vs ${SOURCE_META[runnerUpRow.source]?.label || runnerUpRow.source}`;
  }, [activeQuoteRow, runnerUpRow]);

  const toggleSource = (src) => {
    setDisabledSources((prev) => {
      const next = new Set(prev);
      if (next.has(src)) next.delete(src);
      else next.add(src);
      return next;
    });
  };

  async function executeSwap() {
    if (!wallet.address || wallet.isWatchOnly || !wallet.provider) {
      onOpenConnect();
      return;
    }
    if (!activeQuoteRow || !amountWei) return;

    try {
      setTxState({ stage: 'switching', message: `Verifying ${chain.label} network…`, hash: '', tone: 'warn' });
      if (wallet.chainId !== chain.chainId) {
        await switchWalletChain(wallet.provider, chain);
      }

      setTxState({ stage: 'building', message: `Building ${SOURCE_META[activeQuoteRow.source]?.label} transaction…`, hash: '', tone: 'warn' });
      const built = await fetchJson('/api/swap/build', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          source: activeQuoteRow.source,
          chainKey,
          fromSymbol: fromToken.symbol,
          toSymbol: toToken.symbol,
          amountInWei: amountWei.toString(),
          amountOut: activeQuoteRow.quote.amountOut,
          wallet: wallet.address,
          slippageBps,
          raw: activeQuoteRow.quote.raw,
        }),
      });
      if (!built?.tx) throw new Error('Could not build swap transaction');

      if (!fromToken.isNative && built.tx.spender) {
        const currentAllow = await readTokenAllowance(chainKey, fromToken, wallet.address, built.tx.spender);
        if (currentAllow < amountWei) {
          setTxState({ stage: 'approving', message: `Approve ${fromToken.symbol} in your wallet…`, hash: '', tone: 'warn' });
          await sendApprovalTx(wallet.provider, fromToken.address, built.tx.spender, amountWei);
        }
      }

      setTxState({ stage: 'simulating', message: 'Dry-run simulating via public RPC…', hash: '', tone: 'warn' });
      const sim = await simulateTxOnRpc(chainKey, built.tx, wallet.address);
      if (!sim.ok) throw new Error(`Dry-run blocked signature: ${sim.reason}`);

      setTxState({ stage: 'signing', message: 'Confirm swap in your wallet…', hash: '', tone: 'warn' });
      const sent = await sendWalletTx(wallet.provider, built.tx);

      setTxState({ stage: 'confirming', message: 'Transaction broadcast. Waiting for confirmation…', hash: sent.hash, tone: 'warn' });
      await sent.wait();
      setTxState({ stage: 'done', message: `Swapped via ${SOURCE_META[activeQuoteRow.source]?.label}`, hash: sent.hash, tone: 'ok' });
      fetchQuotes();
    } catch (e) {
      setTxState({
        stage: 'error',
        message: String(e?.shortMessage || e?.reason || e?.message || 'Swap failed').slice(0, 140),
        hash: '',
        tone: 'err',
      });
    }
  }

  const allRows = quoteState.data?.all || [];
  const goodCount = quoteState.data?.good?.length || 0;
  const bestSource = quoteState.data?.best?.source || null;
  const isBestActive = Boolean(activeQuoteRow && bestSource && activeQuoteRow.source === bestSource);

  const swapButtonLabel = !amountWei
    ? 'Enter an amount'
    : quoteState.loading
      ? 'Comparing live quotes…'
      : !activeQuoteRow
        ? 'No executable route'
        : !wallet.address || wallet.isWatchOnly
          ? 'Connect Wallet to Swap'
          : needsApproval
            ? `Approve & Swap via ${SOURCE_META[activeQuoteRow.source]?.label}`
            : `Swap via ${SOURCE_META[activeQuoteRow.source]?.label}`;

  return (
    <div className="workbench">
      {/* LEFT: Action Core */}
      <div className="stack">
        <div className="card">
          <div className="card-header">
            <div>
              <div className="card-kicker">Multi-Source Aggregator</div>
              <h2 className="card-title">Same-Chain Swap</h2>
            </div>
            <div style={{ display: 'flex', gap: 6 }}>
              <button
                type="button"
                className="btn-secondary"
                style={{ minHeight: 34, padding: '0 10px', fontSize: 12 }}
                onClick={onOpenDrawer}
              >
                <Layers size={13} /> All 9 Chains
              </button>
              <button
                type="button"
                className="btn-secondary"
                style={{ minHeight: 34, padding: '0 10px', fontSize: 12 }}
                onClick={fetchQuotes}
                disabled={quoteState.loading}
                aria-label="Refresh quotes"
              >
                <RefreshCw size={13} className={quoteState.loading ? 'spinner' : ''} />
              </button>
            </div>
          </div>

          {/* 9 Chains Strip */}
          <div className="chain-strip" role="group" aria-label="Select blockchain network" style={{ marginBottom: 14 }}>
            {CHAIN_LIST.map((c) => (
              <button
                key={c.key}
                type="button"
                className={`chain-pill ${c.key === chainKey ? 'active' : ''}`}
                onClick={() => onChainChange(c.key)}
              >
                <span className="chain-dot" style={{ background: c.color }} />
                {c.label}
              </button>
            ))}
          </div>

          {/* You Pay Well */}
          <div className="token-well">
            <div className="well-top">
              <span>You pay</span>
              <span>
                Balance:{' '}
                <span className="mono">
                  {balances.from !== null ? fmtUnits(balances.from.toString(), fromToken.decimals, 5) : '—'}
                </span>
                {balances.from !== null && balances.from > 0n && (
                  <button
                    type="button"
                    className="max-btn"
                    onClick={() => {
                      const raw = fromToken.isNative
                        ? balances.from > 500000000000000n
                          ? balances.from - 500000000000000n
                          : balances.from
                        : balances.from;
                      setFromAmount(fmtUnits(raw.toString(), fromToken.decimals, 6).replace(/,/g, ''));
                    }}
                  >
                    MAX
                  </button>
                )}
              </span>
            </div>
            <div className="well-main">
              <input
                className="amount-input"
                type="number"
                inputMode="decimal"
                min="0"
                step="any"
                placeholder="0.0"
                value={fromAmount}
                onChange={(e) => setFromAmount(e.target.value)}
                aria-label="Amount to pay"
              />
              <button type="button" className="token-trigger" onClick={() => setPickerSide('from')}>
                <span className="token-avatar" style={{ background: tokenHue(fromToken.symbol) }}>
                  {fromToken.symbol.slice(0, 2).toUpperCase()}
                </span>
                <span>{fromToken.symbol}</span>
                <ChevronDown size={15} />
              </button>
            </div>
          </div>

          {/* Flip */}
          <div className="flip-wrap">
            <button type="button" className="flip-btn" onClick={flipPair} aria-label="Reverse token pair">
              <ArrowUpDown size={16} />
            </button>
          </div>

          {/* You Receive Well */}
          <div className="token-well" style={{ marginBottom: 14 }}>
            <div className="well-top">
              <span>You receive {activeQuoteRow ? `via ${SOURCE_META[activeQuoteRow.source]?.label}` : ''}</span>
              <span>
                Balance:{' '}
                <span className="mono">
                  {balances.to !== null ? fmtUnits(balances.to.toString(), toToken.decimals, 5) : '—'}
                </span>
              </span>
            </div>
            <div className="well-main">
              <input
                className="amount-input"
                type="text"
                readOnly
                placeholder={quoteState.loading ? 'Quoting…' : '0.0'}
                value={outputDisplay}
                aria-label="Estimated amount received"
              />
              <button type="button" className="token-trigger" onClick={() => setPickerSide('to')}>
                <span className="token-avatar" style={{ background: tokenHue(toToken.symbol) }}>
                  {toToken.symbol.slice(0, 2).toUpperCase()}
                </span>
                <span>{toToken.symbol}</span>
                <ChevronDown size={15} />
              </button>
            </div>
            {activeQuoteRow?.quote?.amountOutUsd > 0 && (
              <div style={{ fontSize: 12, color: 'var(--muted)', marginTop: 4 }} className="mono">
                ≈ {fmtUsd(activeQuoteRow.quote.amountOutUsd)}
              </div>
            )}
          </div>

          {/* Slippage + Fee Disclosure */}
          <div className="fee-banner" style={{ marginBottom: 10 }}>
            <div style={{ display: 'flex', alignItems: 'center', gap: 7 }}>
              <SlidersHorizontal size={14} style={{ color: 'var(--gold)' }} />
              <span style={{ color: 'var(--text-soft)' }}>Slippage cap</span>
            </div>
            <div className="chip-row" style={{ gap: 6 }}>
              {SLIPPAGE_PRESETS.map((s) => (
                <button
                  key={s.bps}
                  type="button"
                  className={`chip ${slippageBps === s.bps ? 'active' : ''}`}
                  style={{ minHeight: 30, padding: '0 10px', fontSize: 12 }}
                  onClick={() => onSlippageChange(s.bps)}
                >
                  {s.label}
                </button>
              ))}
            </div>
          </div>

          <div className="fee-banner" style={{ marginBottom: 16 }}>
            <span style={{ color: 'var(--text-soft)' }}>
              Bushido Integrator Fee <span style={{ color: 'var(--muted)' }}>(capped ≤ 1%)</span>
            </span>
            <strong className="mono" style={{ color: 'var(--gold-bright)' }}>
              {FEE_ENABLED ? `${(FEE_BPS / 100).toFixed(2)}%` : '0.00%'}
            </strong>
          </div>

          <button
            type="button"
            className="btn-primary"
            disabled={!amountWei || quoteState.loading || !activeQuoteRow || ['building', 'simulating', 'signing', 'confirming'].includes(txState.stage)}
            onClick={executeSwap}
          >
            {quoteState.loading && <span className="spinner" />}
            {swapButtonLabel}
          </button>

          {(quoteState.error || txState.message) && (
            <div
              role="status"
              style={{
                marginTop: 12,
                padding: '10px 14px',
                borderRadius: 12,
                fontSize: 13,
                background:
                  txState.tone === 'ok'
                    ? 'var(--jade-dim)'
                    : txState.tone === 'err' || quoteState.error
                      ? 'var(--vermilion-dim)'
                      : 'var(--amber-dim)',
                color:
                  txState.tone === 'ok'
                    ? 'var(--jade)'
                    : txState.tone === 'err' || quoteState.error
                      ? '#f48c86'
                      : '#f7c852',
              }}
            >
              {txState.message || quoteState.error}
              {txState.hash && (
                <a
                  href={`${chain.explorer}/tx/${txState.hash}`}
                  target="_blank"
                  rel="noreferrer"
                  style={{ display: 'inline-flex', alignItems: 'center', gap: 4, marginLeft: 8 }}
                >
                  View Tx <ExternalLink size={12} />
                </a>
              )}
            </div>
          )}
        </div>

        {/* Pre-sign Safety Checks Card */}
        <div className="card">
          <div className="card-header" style={{ marginBottom: 10 }}>
            <h3 className="card-title" style={{ fontSize: 14.5 }}>
              <ShieldCheck size={16} style={{ color: 'var(--jade)' }} /> Pre-Sign Guardrails
            </h3>
            <span className="badge badge-jade">Non-Custodial</span>
          </div>
          <div className="safety-list">
            <div className="safety-item ok">
              <CheckCircle2 size={15} style={{ color: 'var(--jade)', flex: 'none' }} />
              <span>Slippage locked within 0.1% – 1.0% discipline band ({(slippageBps / 100).toFixed(2)}%)</span>
            </div>
            <div className="safety-item ok">
              <CheckCircle2 size={15} style={{ color: 'var(--jade)', flex: 'none' }} />
              <span>Public RPC `eth_call` dry-run blocks signature if swap would revert</span>
            </div>
            <div className="safety-item">
              {wallet.address && !wallet.isWatchOnly ? (
                <CheckCircle2 size={15} style={{ color: 'var(--jade)', flex: 'none' }} />
              ) : (
                <AlertTriangle size={15} style={{ color: 'var(--amber)', flex: 'none' }} />
              )}
              <span>
                {wallet.address && !wallet.isWatchOnly
                  ? `Signer ready on ${chain.label}`
                  : 'Connect an EIP-6963 wallet to sign and submit'}
              </span>
            </div>
          </div>
        </div>
      </div>

      {/* RIGHT: Live Route Comparison & Telemetry */}
      <div className="stack">
        <div className="card">
          <div className="card-header">
            <div>
              <div className="card-kicker">Best Execution Route</div>
              <h2 className="card-title">
                {activeQuoteRow ? (
                  <>
                    <Sparkles size={16} style={{ color: 'var(--jade)' }} />
                    {SOURCE_META[activeQuoteRow.source]?.label || activeQuoteRow.source}
                  </>
                ) : (
                  'Awaiting Quote'
                )}
              </h2>
            </div>
            <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
              {isBestActive && <span className="badge badge-jade">BEST PRICE</span>}
              {deltaVsSecond && <span className="badge badge-gold">{deltaVsSecond}</span>}
            </div>
          </div>

          <div className="kv-grid">
            <span className="kv-k">Rate</span>
            <span className="kv-v mono">{effectiveRate}</span>
            <span className="kv-k">Minimum received ({(slippageBps / 100).toFixed(2)}% slip)</span>
            <span className="kv-v mono">{minReceived}</span>
            <span className="kv-k">Est. network gas</span>
            <span className="kv-v mono">
              {activeQuoteRow?.quote?.gasUsd ? fmtUsd(activeQuoteRow.quote.gasUsd) : 'Quoted at sign'}
            </span>
            <span className="kv-k">Active quotes on {chain.label}</span>
            <span className="kv-v mono">
              {goodCount} live / {chain.sources.length} sources
            </span>
          </div>
        </div>

        <div className="card">
          <div className="card-header">
            <div>
              <div className="card-kicker">Parallel Quote Fan-Out</div>
              <h3 className="card-title">Compare All Liquidity Sources</h3>
            </div>
            <span style={{ fontSize: 12, color: 'var(--muted)' }}>Click any row to route</span>
          </div>

          <div className="table-wrapper" tabIndex={0} role="region" aria-label="Liquidity source quote comparison">
            <table className="data-table stackable">
              <caption>
                {chain.label}: {fromAmount || '0'} {fromToken.symbol} → {toToken.symbol}
              </caption>
              <thead>
                <tr>
                  <th scope="col">Source</th>
                  <th scope="col" className="num-col">Output ({toToken.symbol})</th>
                  <th scope="col" className="num-col">Gas</th>
                  <th scope="col" className="num-col">Status</th>
                </tr>
              </thead>
              <tbody>
                {allRows.length === 0 ? (
                  <tr>
                    <td colSpan={4} style={{ textAlign: 'center', color: 'var(--muted)', padding: 24 }}>
                      {quoteState.loading ? 'Fetching parallel quotes from liquidity sources…' : 'Enter an amount to compare live quotes.'}
                    </td>
                  </tr>
                ) : (
                  [...allRows]
                    .sort((a, b) => {
                      if (a.ok && b.ok) return BigInt(a.quote.amountOut) < BigInt(b.quote.amountOut) ? 1 : -1;
                      if (a.ok) return -1;
                      if (b.ok) return 1;
                      return 0;
                    })
                    .map((row) => {
                      const meta = SOURCE_META[row.source] || { label: row.source, tag: '' };
                      const isWinner = row.ok && bestSource && row.source === bestSource;
                      const isSelected = row.ok && row.source === activeQuoteRow?.source;
                      return (
                        <tr
                          key={row.source}
                          className={`${row.ok ? 'selectable' : ''} ${isWinner ? 'winner' : ''} ${isSelected ? 'selected' : ''}`}
                          onClick={() => row.ok && setSelectedSource(row.source)}
                        >
                          <th scope="row">
                            <div style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
                              <strong>{meta.label}</strong>
                              {isWinner && <span className="badge badge-jade">BEST</span>}
                            </div>
                            <div style={{ fontSize: 11, color: 'var(--muted)', fontWeight: 400 }}>
                              {meta.tag}
                              {row.quote?.poolKind ? ` · ${row.quote.poolKind}` : ''}
                              {row.quote?.tool ? ` · ${row.quote.tool}` : ''}
                            </div>
                          </th>
                          <td data-label="Output" className="num-col">
                            {row.ok ? (
                              <div>
                                <strong style={{ color: isWinner ? 'var(--jade)' : 'var(--text)' }}>
                                  {fmtUnits(row.quote.amountOut, toToken.decimals, 6)}
                                </strong>
                                {row.quote.amountOutUsd > 0 && (
                                  <div style={{ fontSize: 11, color: 'var(--muted)' }}>
                                    {fmtUsd(row.quote.amountOutUsd)}
                                  </div>
                                )}
                              </div>
                            ) : (
                              <span style={{ color: 'var(--muted)' }}>—</span>
                            )}
                          </td>
                          <td data-label="Gas" className="num-col">
                            {row.ok && row.quote.gasUsd ? fmtUsd(row.quote.gasUsd) : '—'}
                          </td>
                          <td data-label="Status" className="num-col">
                            {row.ok ? (
                              <span style={{ color: 'var(--jade)', fontSize: 12 }}>
                                {row.ms ? `${row.ms}ms` : 'Ready'}
                              </span>
                            ) : (
                              <span
                                style={{
                                  color: row.needsKey ? 'var(--amber)' : 'var(--muted)',
                                  fontSize: 12,
                                  display: 'inline-flex',
                                  alignItems: 'center',
                                  gap: 4,
                                }}
                              >
                                {row.needsKey ? <KeyRound size={12} /> : <XCircle size={12} />}
                                {row.reason}
                              </span>
                            )}
                          </td>
                        </tr>
                      );
                    })
                )}
              </tbody>
            </table>
          </div>
        </div>

        <div className="card">
          <div className="card-header" style={{ marginBottom: 10 }}>
            <h3 className="card-title" style={{ fontSize: 14 }}>
              Enabled Sources on {chain.label}
            </h3>
            <span style={{ fontSize: 11.5, color: 'var(--muted)' }}>Click to toggle · Dashed = server key required</span>
          </div>
          <div className="chip-row">
            {chain.sources.map((src) => {
              const meta = SOURCE_META[src] || { label: src, tag: '' };
              const needsKey = /key/i.test(meta.tag) && !serverKeys?.[src];
              const isOff = disabledSources.has(src);
              return (
                <button
                  key={src}
                  type="button"
                  className={`chip ${isOff ? 'off' : 'active'} ${needsKey ? 'keyed' : ''}`}
                  onClick={() => toggleSource(src)}
                >
                  {needsKey && <KeyRound size={12} />}
                  {meta.label}
                </button>
              );
            })}
          </div>
        </div>
      </div>

      <TokenDialog
        open={Boolean(pickerSide)}
        onClose={() => setPickerSide(null)}
        title={pickerSide === 'from' ? 'Select Token to Pay' : 'Select or Import Token to Receive'}
        chain={chain}
        tokens={allTokens}
        selectedSymbol={pickerSide === 'from' ? fromToken.symbol : toToken.symbol}
        onImportCustomToken={(tok) => onImportCustomToken(chainKey, tok)}
        onSelect={(sym) => {
          if (pickerSide === 'from') {
            if (sym === toToken.symbol) setToSymbol(fromToken.symbol);
            setFromSymbol(sym);
          } else {
            if (sym === fromToken.symbol) setFromSymbol(toToken.symbol);
            setToSymbol(sym);
          }
        }}
      />
    </div>
  );
}
