import React, { useCallback, useEffect, useMemo, useState } from 'react';
import {
  ArrowRightLeft,
  Fuel,
  RefreshCw,
  ShieldCheck,
  Copy,
  Check,
  Activity,
  AlertTriangle,
  ExternalLink,
} from 'lucide-react';
import { CHAINS } from '../dex/chains.js';
import { fmtUnits, parseTokenAmount, shortAddr } from '../lib/format.js';

const BRIDGE_PROVIDERS = [
  { id: 'near', label: 'NEAR Intents', chains: ['base', 'monad', 'optimism', 'ethereum'], note: 'Cross-asset · 1-time verified deposit address' },
  { id: 'relay', label: 'Relay', chains: ['base', 'monad', 'optimism', 'ethereum', 'arbitrum', 'avalanche', 'bsc', 'ink', 'unichain'], note: 'Fast solver fill · covers Ink & Unichain' },
  { id: 'stargate', label: 'Stargate V2', chains: ['base', 'optimism', 'ethereum', 'arbitrum', 'avalanche', 'bsc'], note: 'LayerZero V2 · same-asset pools' },
  { id: 'aori', label: 'Aori', chains: ['base', 'monad', 'optimism', 'ethereum', 'arbitrum', 'bsc'], note: 'EIP-712 gasless intent orders' },
];

const GAS_TARGETS = [
  { chainKey: 'monad', label: 'MON on Monad', hot: true },
  { chainKey: 'base', label: 'ETH on Base', hot: false },
  { chainKey: 'optimism', label: 'ETH on Optimism', hot: true },
  { chainKey: 'ethereum', label: 'ETH on Ethereum', hot: false },
];

const GAS_AMOUNTS = ['1', '3', '5', '10'];

export default function BridgeView({ wallet, onOpenConnect }) {
  const [health, setHealth] = useState({ loading: true, data: null, error: '' });

  // Get Gas quick-fueler
  const [gasTarget, setGasTarget] = useState('monad');
  const [gasFromChain, setGasFromChain] = useState('base');
  const [gasUsd, setGasUsd] = useState('3');

  // Bridge form state (preserved across tab switches)
  const [fromChain, setFromChain] = useState('base');
  const [toChain, setToChain] = useState('monad');
  const [fromSymbol, setFromSymbol] = useState('USDC');
  const [toSymbol, setToSymbol] = useState('MON');
  const [amount, setAmount] = useState('5');
  const [provider, setProvider] = useState('near');

  const [quote, setQuote] = useState({ loading: false, error: '', data: null });
  const [intent, setIntent] = useState({ loading: false, error: '', data: null, status: null });
  const [copied, setCopied] = useState(false);

  const loadHealth = useCallback(async (force = false) => {
    setHealth((prev) => ({ ...prev, loading: true, error: '' }));
    try {
      const r = await fetch(`/api/bridge/health${force ? '?refresh=1' : ''}`);
      const j = await r.json();
      if (!r.ok) throw new Error(j.error || `Health ${r.status}`);
      setHealth({ loading: false, data: j, error: '' });
    } catch (e) {
      setHealth({ loading: false, data: null, error: String(e?.message || e) });
    }
  }, []);

  useEffect(() => {
    loadHealth(false);
  }, [loadHealth]);

  const fromChainObj = CHAINS[fromChain];
  const toChainObj = CHAINS[toChain];

  const fromTokens = useMemo(() => fromChainObj.tokens.slice(0, 12), [fromChainObj]);
  const toTokens = useMemo(() => toChainObj.tokens.slice(0, 12), [toChainObj]);

  const fromToken = useMemo(
    () => fromChainObj.tokens.find((t) => t.symbol === fromSymbol) || fromChainObj.tokens[0],
    [fromChainObj, fromSymbol],
  );
  const toToken = useMemo(
    () => toChainObj.tokens.find((t) => t.symbol === toSymbol) || toChainObj.tokens[0],
    [toChainObj, toSymbol],
  );

  const supportedProviders = useMemo(
    () => BRIDGE_PROVIDERS.filter((p) => p.chains.includes(fromChain) && p.chains.includes(toChain)),
    [fromChain, toChain],
  );

  useEffect(() => {
    if (supportedProviders.length && !supportedProviders.some((p) => p.id === provider)) {
      setProvider(supportedProviders[0].id);
    }
  }, [supportedProviders, provider]);

  const applyGetGas = () => {
    const src = gasFromChain === gasTarget ? (gasTarget === 'base' ? 'optimism' : 'base') : gasFromChain;
    setFromChain(src);
    setToChain(gasTarget);
    setFromSymbol('USDC');
    setToSymbol(CHAINS[gasTarget].native);
    setAmount(gasUsd);
    setProvider('near');
    setIntent({ loading: false, error: '', data: null, status: null });
  };

  const flipChains = () => {
    setFromChain(toChain);
    setToChain(fromChain);
    setFromSymbol(toToken.symbol);
    setToSymbol(fromToken.symbol);
    setQuote({ loading: false, error: '', data: null });
    setIntent({ loading: false, error: '', data: null, status: null });
  };

  const fetchBridgeQuote = useCallback(async () => {
    const wei = parseTokenAmount(amount, fromToken.decimals);
    if (!wei || wei <= 0n || fromChain === toChain) {
      setQuote({ loading: false, error: '', data: null });
      return;
    }
    const probeWallet = wallet.address || '0xBA397fAae1D5Fe10C0356f2e585bef34577ab111';
    setQuote({ loading: true, error: '', data: null });

    try {
      if (provider === 'near') {
        const r = await fetch('/api/near/quote', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({
            fromChainId: fromChainObj.chainId,
            toChainId: toChainObj.chainId,
            fromToken: fromToken.isNative ? 'native' : fromToken.address,
            toToken: toToken.isNative ? 'native' : toToken.address,
            amountAtomic: wei.toString(),
            wallet: probeWallet,
            slippageBps: 100,
          }),
        });
        const j = await r.json();
        if (!r.ok) throw new Error(j.error || 'NEAR Intents quote failed');
        const q = j.quote?.quote || j.quote;
        setQuote({
          loading: false,
          error: '',
          data: {
            provider: 'NEAR Intents',
            amountOut: q?.amountOut || '0',
            minOut: q?.minAmountOut || q?.amountOut || '0',
            amountOutUsd: Number(q?.amountOutUsd || 0),
            timeEst: q?.timeEstimate ? `~${q.timeEstimate}s` : '~30s',
            raw: j,
          },
        });
      } else if (provider === 'relay') {
        const r = await fetch('/api/relay/quote', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({
            fromChainId: fromChainObj.chainId,
            toChainId: toChainObj.chainId,
            fromToken: fromToken.isNative ? 'native' : fromToken.address,
            toToken: toToken.isNative ? 'native' : toToken.address,
            amountAtomic: wei.toString(),
            wallet: probeWallet,
          }),
        });
        const j = await r.json();
        if (!r.ok) throw new Error(j.error || 'Relay quote failed');
        const q = j.quote;
        setQuote({
          loading: false,
          error: '',
          data: {
            provider: 'Relay',
            amountOut: q?.details?.currencyOut?.amount || q?.amountOut || '0',
            minOut: q?.details?.currencyOut?.minimumAmount || q?.details?.currencyOut?.amount || '0',
            amountOutUsd: Number(q?.details?.currencyOut?.amountUsd || 0),
            timeEst: q?.details?.timeEstimate ? `~${q.details.timeEstimate}s` : '~15s',
            raw: q,
          },
        });
      } else if (provider === 'stargate') {
        const tokenRef = fromToken.isNative ? 'NATIVE' : fromToken.symbol;
        const r = await fetch('/api/stargate/quote', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({
            fromChainId: fromChainObj.chainId,
            toChainId: toChainObj.chainId,
            tokenRef,
            amountAtomic: wei.toString(),
            recipient: probeWallet,
          }),
        });
        const j = await r.json();
        if (!r.ok) throw new Error(j.error || 'Stargate quote failed (same-asset only)');
        setQuote({
          loading: false,
          error: '',
          data: {
            provider: 'Stargate V2',
            amountOut: j.quote?.minAmountLD || j.quote?.amountOut || '0',
            minOut: j.quote?.minAmountLD || '0',
            amountOutUsd: 0,
            timeEst: '~45s',
            raw: j.quote,
          },
        });
      } else if (provider === 'aori') {
        const r = await fetch('/api/aori/quote', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({
            fromChainKey: fromChain,
            toChainKey: toChain,
            fromToken: fromToken.isNative ? 'native' : fromToken.address,
            toToken: toToken.isNative ? 'native' : toToken.address,
            amountAtomic: wei.toString(),
            wallet: probeWallet,
          }),
        });
        const j = await r.json();
        if (!r.ok) throw new Error(j.error || 'Aori quote failed');
        setQuote({
          loading: false,
          error: '',
          data: {
            provider: 'Aori',
            amountOut: j.order?.outputAmount || '0',
            minOut: j.order?.outputAmount || '0',
            amountOutUsd: 0,
            timeEst: '~20s',
            raw: j,
          },
        });
      }
    } catch (e) {
      setQuote({ loading: false, error: String(e?.message || e), data: null });
    }
  }, [amount, fromToken, toToken, fromChain, toChain, fromChainObj.chainId, toChainObj.chainId, provider, wallet.address]);

  useEffect(() => {
    const t = setTimeout(fetchBridgeQuote, 400);
    return () => clearTimeout(t);
  }, [fetchBridgeQuote]);

  async function createNearIntent() {
    if (!wallet.address) {
      onOpenConnect();
      return;
    }
    const wei = parseTokenAmount(amount, fromToken.decimals);
    if (!wei) return;
    setIntent({ loading: true, error: '', data: null, status: null });
    try {
      const r = await fetch('/api/near/intent', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          fromChainId: fromChainObj.chainId,
          toChainId: toChainObj.chainId,
          fromToken: fromToken.isNative ? 'native' : fromToken.address,
          toToken: toToken.isNative ? 'native' : toToken.address,
          amountAtomic: wei.toString(),
          wallet: wallet.address,
          slippageBps: 100,
        }),
      });
      const j = await r.json();
      if (!r.ok) throw new Error(j.error || 'Could not create deposit intent');
      const q = j.quote?.quote || j.quote;
      setIntent({ loading: false, error: '', data: q, status: 'PENDING_DEPOSIT' });
    } catch (e) {
      setIntent({ loading: false, error: String(e?.message || e), data: null, status: null });
    }
  }

  const healthSources = health.data?.sources || [];

  return (
    <div className="stack">
      {/* Live Bridge Health Strip */}
      <div className="card">
        <div className="card-header" style={{ marginBottom: 10 }}>
          <div>
            <div className="card-kicker">Canary 1-USDC Live Probes</div>
            <h2 className="card-title">
              <Activity size={17} style={{ color: 'var(--jade)' }} /> Cross-Chain Bridge Health
            </h2>
          </div>
          <button
            type="button"
            className="btn-secondary"
            style={{ minHeight: 36, padding: '0 12px' }}
            onClick={() => loadHealth(true)}
            disabled={health.loading}
          >
            <RefreshCw size={14} className={health.loading ? 'spinner' : ''} /> Re-probe
          </button>
        </div>

        <div className="chip-row">
          {health.loading && !healthSources.length ? (
            <span style={{ fontSize: 13, color: 'var(--muted)' }}>Running read-only 1 USDC canary probes across providers…</span>
          ) : healthSources.length ? (
            healthSources.map((s) => {
              const st = s.status || 'unknown';
              const cls =
                st === 'live' ? 'badge-jade' : st === 'degraded' ? 'badge-amber' : st === 'down' ? 'badge-red' : 'badge-gold';
              return (
                <div key={s.id} className="chip" style={{ cursor: 'default' }}>
                  <span
                    className={`status-dot ${st === 'degraded' ? 'watch' : st === 'down' ? 'down' : st === 'unknown' ? 'unknown' : ''}`}
                  />
                  <strong>{s.label || s.id}</strong>
                  <span className={`badge ${cls}`}>{st}</span>
                  {s.ms ? <span className="mono" style={{ fontSize: 11, color: 'var(--muted)' }}>{s.ms}ms</span> : null}
                </div>
              );
            })
          ) : (
            <span style={{ fontSize: 13, color: 'var(--muted)' }}>
              {health.error || 'No probe data available yet.'}
            </span>
          )}
        </div>
      </div>

      <div className="workbench">
        {/* LEFT: Bridge Form */}
        <div className="card">
          <div className="card-header">
            <div>
              <div className="card-kicker">4-Provider Aggregator</div>
              <h2 className="card-title">Cross-Chain Bridge</h2>
            </div>
            <span className="badge badge-slate">9 Networks</span>
          </div>

          {/* From Chain & Token */}
          <div className="token-well">
            <div className="well-top">
              <span>From Chain</span>
              <span className="mono" style={{ color: fromChainObj.color }}>Chain {fromChainObj.chainId}</span>
            </div>
            <div style={{ display: 'flex', gap: 10, marginBottom: 10 }}>
              <select
                className="search-input"
                value={fromChain}
                onChange={(e) => {
                  const next = e.target.value;
                  setFromChain(next);
                  setFromSymbol(CHAINS[next].tokens[1]?.symbol || CHAINS[next].tokens[0].symbol);
                }}
                aria-label="Source bridge chain"
              >
                {Object.values(CHAINS).map((c) => (
                  <option key={c.key} value={c.key}>
                    {c.label} ({c.native})
                  </option>
                ))}
              </select>
              <select
                className="search-input"
                style={{ maxWidth: 140 }}
                value={fromToken.symbol}
                onChange={(e) => setFromSymbol(e.target.value)}
                aria-label="Source bridge token"
              >
                {fromTokens.map((t) => (
                  <option key={t.symbol} value={t.symbol}>
                    {t.symbol}
                  </option>
                ))}
              </select>
            </div>
            <input
              className="amount-input"
              type="number"
              inputMode="decimal"
              min="0"
              step="any"
              placeholder="0.0"
              value={amount}
              onChange={(e) => setAmount(e.target.value)}
              aria-label="Amount to bridge"
            />
          </div>

          <div className="flip-wrap">
            <button type="button" className="flip-btn" onClick={flipChains} aria-label="Reverse bridge chains">
              <ArrowRightLeft size={16} />
            </button>
          </div>

          {/* To Chain & Token */}
          <div className="token-well" style={{ marginBottom: 14 }}>
            <div className="well-top">
              <span>Destination Chain</span>
              <span className="mono" style={{ color: toChainObj.color }}>Chain {toChainObj.chainId}</span>
            </div>
            <div style={{ display: 'flex', gap: 10, marginBottom: 10 }}>
              <select
                className="search-input"
                value={toChain}
                onChange={(e) => {
                  const next = e.target.value;
                  setToChain(next);
                  setToSymbol(CHAINS[next].tokens[0].symbol);
                }}
                aria-label="Destination bridge chain"
              >
                {Object.values(CHAINS).map((c) => (
                  <option key={c.key} value={c.key}>
                    {c.label} ({c.native})
                  </option>
                ))}
              </select>
              <select
                className="search-input"
                style={{ maxWidth: 140 }}
                value={toToken.symbol}
                onChange={(e) => setToSymbol(e.target.value)}
                aria-label="Destination bridge token"
              >
                {toTokens.map((t) => (
                  <option key={t.symbol} value={t.symbol}>
                    {t.symbol}
                  </option>
                ))}
              </select>
            </div>
            <input
              className="amount-input"
              type="text"
              readOnly
              placeholder={quote.loading ? 'Quoting…' : '0.0'}
              value={quote.data ? fmtUnits(quote.data.amountOut, toToken.decimals, 6) : ''}
              aria-label="Estimated destination amount"
            />
          </div>

          {/* Provider Selector */}
          <div style={{ marginBottom: 14 }}>
            <div className="card-kicker" style={{ marginBottom: 8 }}>
              Bridge Provider
            </div>
            <div className="chip-row">
              {supportedProviders.map((p) => (
                <button
                  key={p.id}
                  type="button"
                  className={`chip ${provider === p.id ? 'active' : ''}`}
                  onClick={() => setProvider(p.id)}
                >
                  {p.label}
                </button>
              ))}
              {supportedProviders.length === 0 && (
                <span style={{ fontSize: 12.5, color: 'var(--muted)' }}>Pick two different chains to see routes.</span>
              )}
            </div>
          </div>

          {quote.error && (
            <div role="alert" className="badge badge-red" style={{ padding: '10px 12px', borderRadius: 12, marginBottom: 12, width: '100%' }}>
              <AlertTriangle size={14} /> {quote.error}
            </div>
          )}

          <button
            type="button"
            className="btn-primary"
            disabled={quote.loading || !quote.data || fromChain === toChain || intent.loading}
            onClick={() => (provider === 'near' ? createNearIntent() : !wallet.address && onOpenConnect())}
          >
            {intent.loading && <span className="spinner" />}
            {!wallet.address
              ? 'Connect Wallet to Bridge'
              : provider === 'near'
                ? 'Generate Verified NEAR Deposit Intent'
                : `Bridge via ${BRIDGE_PROVIDERS.find((p) => p.id === provider)?.label}`}
          </button>
        </div>

        {/* RIGHT: Get Gas + Quote Summary + Review-Before-You-Pay */}
        <div className="stack">
          {/* ⛽ Get Gas Quick Fueler */}
          <div className="card">
            <div className="card-header" style={{ marginBottom: 10 }}>
              <div>
                <div className="card-kicker">Instant Gas Refuel</div>
                <h3 className="card-title">
                  <Fuel size={16} style={{ color: 'var(--gold)' }} /> Get Gas Across Chains
                </h3>
              </div>
              <span className="badge badge-gold">NEAR Intents · HOT</span>
            </div>
            <p style={{ fontSize: 13, color: 'var(--text-soft)', margin: '0 0 12px' }}>
              Pay with USDC on one chain and receive native MON or ETH gas straight in your wallet on the destination chain.
            </p>
            <div className="chip-row" style={{ marginBottom: 10 }}>
              {GAS_TARGETS.map((g) => (
                <button
                  key={g.chainKey}
                  type="button"
                  className={`chip ${gasTarget === g.chainKey ? 'active' : ''}`}
                  onClick={() => setGasTarget(g.chainKey)}
                >
                  {g.hot ? '🔥 ' : ''}
                  {g.label}
                </button>
              ))}
            </div>
            <div style={{ display: 'flex', gap: 8, alignItems: 'center', flexWrap: 'wrap', marginBottom: 12 }}>
              {GAS_AMOUNTS.map((amt) => (
                <button
                  key={amt}
                  type="button"
                  className={`chip ${gasUsd === amt ? 'active' : ''}`}
                  onClick={() => setGasUsd(amt)}
                >
                  ${amt} USDC
                </button>
              ))}
              <select
                className="search-input"
                style={{ width: 'auto', minHeight: 36, padding: '4px 10px', fontSize: 12.5 }}
                value={gasFromChain}
                onChange={(e) => setGasFromChain(e.target.value)}
                aria-label="Pay USDC from chain"
              >
                <option value="base">Pay from Base</option>
                <option value="optimism">Pay from Optimism</option>
                <option value="ethereum">Pay from Ethereum</option>
                <option value="monad">Pay from Monad</option>
              </select>
            </div>
            <button type="button" className="btn-secondary" style={{ width: '100%' }} onClick={applyGetGas}>
              Load ${gasUsd} USDC → {CHAINS[gasTarget].native} ({CHAINS[gasTarget].label}) Quote
            </button>
          </div>

          {/* Quote Telemetry */}
          <div className="card">
            <div className="card-header" style={{ marginBottom: 10 }}>
              <h3 className="card-title" style={{ fontSize: 15 }}>
                Route Verification &amp; Telemetry
              </h3>
              {quote.data && <span className="badge badge-jade">{quote.data.timeEst}</span>}
            </div>
            {quote.data ? (
              <div className="kv-grid">
                <span className="kv-k">Provider</span>
                <span className="kv-v">{quote.data.provider}</span>
                <span className="kv-k">Expected delivery</span>
                <span className="kv-v mono">
                  {fmtUnits(quote.data.amountOut, toToken.decimals, 6)} {toToken.symbol} ({toChainObj.label})
                </span>
                <span className="kv-k">Guaranteed minimum</span>
                <span className="kv-v mono">
                  {fmtUnits(quote.data.minOut, toToken.decimals, 6)} {toToken.symbol}
                </span>
                <span className="kv-k">Recipient &amp; refund address</span>
                <span className="kv-v mono">{wallet.address ? shortAddr(wallet.address) : 'Connect wallet'}</span>
              </div>
            ) : (
              <div style={{ fontSize: 13, color: 'var(--muted)' }}>
                {quote.loading ? 'Fetching cross-chain quote…' : 'Select source/destination chains and enter an amount.'}
              </div>
            )}
          </div>

          {/* Review Before You Pay Card (NEAR Intents) */}
          {intent.data && (
            <div className="card" style={{ borderColor: 'rgba(45, 212, 150, 0.45)' }}>
              <div className="card-header" style={{ marginBottom: 10 }}>
                <h3 className="card-title" style={{ fontSize: 15 }}>
                  <ShieldCheck size={16} style={{ color: 'var(--jade)' }} /> Review Before You Pay
                </h3>
                <span className="badge badge-jade">Verified Deposit</span>
              </div>
              <div className="steps-bar" style={{ marginBottom: 12 }}>
                <div className="step-pill active">1. Deposit</div>
                <div className="step-pill">2. Solver Fill</div>
                <div className="step-pill">3. Delivered</div>
              </div>
              <div className="token-well" style={{ marginBottom: 10 }}>
                <div className="well-top">
                  <span>One-Time Deposit Address ({fromChainObj.label})</span>
                  <button
                    type="button"
                    className="max-btn"
                    onClick={() => {
                      navigator.clipboard?.writeText(intent.data.depositAddress || '');
                      setCopied(true);
                      setTimeout(() => setCopied(false), 1500);
                    }}
                  >
                    {copied ? <Check size={11} /> : <Copy size={11} />} {copied ? 'Copied' : 'Copy'}
                  </button>
                </div>
                <div className="mono" style={{ fontSize: 12, wordBreak: 'break-all', color: 'var(--gold-bright)' }}>
                  {intent.data.depositAddress}
                </div>
              </div>
              <div style={{ fontSize: 12, color: 'var(--text-soft)' }}>
                Send exactly <strong>{amount} {fromToken.symbol}</strong> on {fromChainObj.label} before the intent expires (~10 min). Refunds automatically return to <span className="mono">{shortAddr(wallet.address)}</span> if unfilled.
              </div>
              {intent.data.depositAddress && (
                <a
                  href={`${fromChainObj.explorer}/address/${intent.data.depositAddress}`}
                  target="_blank"
                  rel="noreferrer"
                  className="btn-secondary"
                  style={{ marginTop: 10, width: '100%' }}
                >
                  Inspect Deposit Address <ExternalLink size={14} />
                </a>
              )}
            </div>
          )}
        </div>
      </div>
    </div>
  );
}
