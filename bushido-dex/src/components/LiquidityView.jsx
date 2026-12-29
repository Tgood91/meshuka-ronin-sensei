import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import {
  Droplets,
  Plus,
  Minus,
  ChevronDown,
  RefreshCw,
  ShieldCheck,
  ShieldAlert,
  CheckCircle2,
  ExternalLink,
  Trash2,
  SlidersHorizontal,
  Layers,
} from 'lucide-react';
import { ethers } from 'ethers';
import { CHAINS } from '../dex/chains.js';
import { fmtUnits, fmtUsd, parseTokenAmount, shortAddr, tokenHue } from '../lib/format.js';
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

const QUICK_PCTS = [25, 50, 75, 100];

export default function LiquidityView({
  wallet,
  chainKey,
  slippageBps,
  mode,
  onModeChange,
  customTokens,
  onImportCustomToken,
  onRemoveCustomToken,
  focusImportSignal,
  onOpenConnect,
  onOpenDrawer,
}) {
  const chain = CHAINS[chainKey];
  const chainCustomTokens = customTokens[chainKey] || [];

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

  const [symbolA, setSymbolA] = useState(chain.tokens[0].symbol);
  const [symbolB, setSymbolB] = useState(chain.tokens[1]?.symbol || chain.tokens[0].symbol);
  const [amountA, setAmountA] = useState('');
  const [amountB, setAmountB] = useState('');
  const [stablePool, setStablePool] = useState(false);
  const [removePct, setRemovePct] = useState(50);
  const [pickerSide, setPickerSide] = useState(null);

  // Inline custom token importer
  const [importAddr, setImportAddr] = useState('');
  const [importState, setImportState] = useState({ loading: false, error: '', preview: null });
  const importInputRef = useRef(null);

  // Pool state & wallet balances
  const [poolState, setPoolState] = useState({ loading: false, error: '', data: null });
  const [balances, setBalances] = useState({ a: null, b: null });
  const [txState, setTxState] = useState({ stage: 'idle', message: '', hash: '', tone: '' });

  // Reset pair defaults smoothly when chain switches
  useEffect(() => {
    const nextChain = CHAINS[chainKey];
    const nextCustom = customTokens[chainKey] || [];
    setSymbolA(nextChain.tokens[0].symbol);
    setSymbolB(nextCustom[0]?.symbol || nextChain.tokens[1]?.symbol || nextChain.tokens[0].symbol);
    setAmountA('');
    setAmountB('');
    setStablePool(false);
    setImportAddr('');
    setImportState({ loading: false, error: '', preview: null });
    setTxState({ stage: 'idle', message: '', hash: '', tone: '' });
  }, [chainKey]);

  // Focus custom token importer when triggered from the top-right Hamburger Menu
  useEffect(() => {
    if (focusImportSignal > 0) {
      importInputRef.current?.focus();
      importInputRef.current?.scrollIntoView({ behavior: 'smooth', block: 'center' });
    }
  }, [focusImportSignal]);

  const tokenA = useMemo(
    () => allTokens.find((t) => t.symbol === symbolA) || allTokens[0],
    [allTokens, symbolA],
  );
  const tokenB = useMemo(
    () => allTokens.find((t) => t.symbol === symbolB) || allTokens[1] || allTokens[0],
    [allTokens, symbolB],
  );

  // Fetch live on-chain AMM reserves & GeckoTerminal discovered pools
  const loadPool = useCallback(async () => {
    if (!tokenA?.address || !tokenB?.address || tokenA.symbol === tokenB.symbol) {
      setPoolState({ loading: false, error: '', data: null });
      return;
    }
    setPoolState((prev) => ({ ...prev, loading: true, error: '' }));
    try {
      const qs = new URLSearchParams({
        chainKey,
        tokenA: tokenA.address,
        tokenB: tokenB.address,
        stable: String(stablePool),
      });
      if (wallet.address) qs.set('wallet', wallet.address);
      const j = await fetchJson(`/api/liquidity/pool?${qs.toString()}`);
      setPoolState({ loading: false, error: '', data: j });
    } catch (e) {
      setPoolState({ loading: false, error: String(e?.message || e), data: null });
    }
  }, [chainKey, tokenA, tokenB, stablePool, wallet.address]);

  useEffect(() => {
    const t = setTimeout(loadPool, 220);
    return () => clearTimeout(t);
  }, [loadPool]);

  // Read live wallet balances for Token A & Token B
  useEffect(() => {
    let cancelled = false;
    if (!wallet.address) {
      setBalances({ a: null, b: null });
      return;
    }
    Promise.allSettled([
      readTokenBalance(chainKey, tokenA, wallet.address),
      readTokenBalance(chainKey, tokenB, wallet.address),
    ]).then(([a, b]) => {
      if (cancelled) return;
      setBalances({
        a: a.status === 'fulfilled' ? a.value : null,
        b: b.status === 'fulfilled' ? b.value : null,
      });
    });
    return () => {
      cancelled = true;
    };
  }, [chainKey, tokenA, tokenB, wallet.address]);

  const pool = poolState.data?.pool;
  const discoveredPools = poolState.data?.discoveredPools || [];
  const amm = poolState.data?.amm;

  // Live reserve ratio (B per 1 A)
  const reserveRatio = useMemo(() => {
    if (!pool?.exists) return null;
    const rA = Number(ethers.formatUnits(BigInt(pool.reserveA || '0'), tokenA.decimals));
    const rB = Number(ethers.formatUnits(BigInt(pool.reserveB || '0'), tokenB.decimals));
    if (!rA || !rB) return null;
    return rB / rA;
  }, [pool, tokenA.decimals, tokenB.decimals]);

  // Auto-sync counterpart amount when an existing pool has reserves
  const handleAmountAChange = (val) => {
    setAmountA(val);
    const num = parseFloat(val);
    if (reserveRatio && Number.isFinite(num) && num > 0) {
      const paired = num * reserveRatio;
      setAmountB(paired >= 100 ? paired.toFixed(4) : paired.toPrecision(6).replace(/\.?0+$/, ''));
    } else if (!val) {
      setAmountB('');
    }
  };

  const handleAmountBChange = (val) => {
    setAmountB(val);
    const num = parseFloat(val);
    if (reserveRatio && Number.isFinite(num) && num > 0) {
      const paired = num / reserveRatio;
      setAmountA(paired >= 100 ? paired.toFixed(4) : paired.toPrecision(6).replace(/\.?0+$/, ''));
    } else if (!val) {
      setAmountA('');
    }
  };

  const applyBalancePct = (side, pct) => {
    const raw = side === 'a' ? balances.a : balances.b;
    const tok = side === 'a' ? tokenA : tokenB;
    if (!raw || raw <= 0n) return;
    let usable = (raw * BigInt(pct)) / 100n;
    if (tok.isNative && pct === 100 && usable > 500000000000000n) {
      usable -= 500000000000000n;
    }
    const formatted = fmtUnits(usable.toString(), tok.decimals, 6).replace(/,/g, '');
    if (side === 'a') handleAmountAChange(formatted);
    else handleAmountBChange(formatted);
  };

  // Inline custom ERC-20 contract verification
  async function inspectCustomToken(e) {
    e?.preventDefault();
    const clean = importAddr.trim();
    if (!ethers.isAddress(clean)) {
      setImportState({ loading: false, error: 'Paste a valid 42-character 0x ERC-20 contract address.', preview: null });
      return;
    }
    setImportState({ loading: true, error: '', preview: null });
    try {
      const tok = await fetchJson(`/api/liquidity/token?chainKey=${encodeURIComponent(chainKey)}&address=${encodeURIComponent(clean)}`);
      setImportState({ loading: false, error: '', preview: tok });
    } catch (err) {
      setImportState({ loading: false, error: String(err?.message || err), preview: null });
    }
  }

  function confirmImportCustom() {
    if (!importState.preview) return;
    const tok = importState.preview;
    onImportCustomToken(chainKey, tok);
    setSymbolB(tok.symbol);
    setImportAddr('');
    setImportState({ loading: false, error: '', preview: null });
  }

  // Computed LP share & withdrawal previews
  const amtAWei = useMemo(() => parseTokenAmount(amountA, tokenA.decimals), [amountA, tokenA.decimals]);
  const amtBWei = useMemo(() => parseTokenAmount(amountB, tokenB.decimals), [amountB, tokenB.decimals]);

  const estSharePct = useMemo(() => {
    if (!amtAWei || amtAWei <= 0n) return '—';
    if (!pool?.exists || BigInt(pool.reserveA || '0') === 0n) return '100% (Initial Pool)';
    const resA = BigInt(pool.reserveA);
    const pct = (Number(amtAWei) / (Number(resA) + Number(amtAWei))) * 100;
    return pct < 0.01 ? '<0.01%' : `${pct.toFixed(2)}%`;
  }, [amtAWei, pool]);

  const spotPriceText = useMemo(() => {
    if (reserveRatio) {
      return `1 ${tokenA.symbol} = ${reserveRatio >= 100 ? reserveRatio.toFixed(2) : reserveRatio.toPrecision(5)} ${tokenB.symbol}`;
    }
    const a = parseFloat(amountA);
    const b = parseFloat(amountB);
    if (a > 0 && b > 0) {
      const r = b / a;
      return `1 ${tokenA.symbol} = ${r >= 100 ? r.toFixed(2) : r.toPrecision(5)} ${tokenB.symbol} (Initial)`;
    }
    return 'Set initial ratio with deposit amounts';
  }, [reserveRatio, amountA, amountB, tokenA.symbol, tokenB.symbol]);

  const userLpWei = BigInt(pool?.userLpBalance || '0');
  const totalLpWei = BigInt(pool?.totalSupply || '0');
  const removeLpWei = (userLpWei * BigInt(removePct)) / 100n;
  const estRemoveAWei = totalLpWei > 0n ? (BigInt(pool?.reserveA || '0') * removeLpWei) / totalLpWei : 0n;
  const estRemoveBWei = totalLpWei > 0n ? (BigInt(pool?.reserveB || '0') * removeLpWei) / totalLpWei : 0n;

  async function executeLiquidity(action) {
    if (!wallet.address || wallet.isWatchOnly || !wallet.provider) {
      onOpenConnect();
      return;
    }
    try {
      setTxState({ stage: 'switching', message: `Checking ${chain.label} network…`, hash: '', tone: 'warn' });
      if (wallet.chainId !== chain.chainId) {
        await switchWalletChain(wallet.provider, chain);
      }

      setTxState({ stage: 'building', message: `Building ${amm?.name || 'AMM'} ${action} liquidity calldata…`, hash: '', tone: 'warn' });
      const body =
        action === 'add'
          ? {
              action: 'add',
              chainKey,
              tokenA,
              tokenB,
              amountAWei: amtAWei?.toString(),
              amountBWei: amtBWei?.toString(),
              stable: stablePool,
              slippageBps,
              wallet: wallet.address,
            }
          : {
              action: 'remove',
              chainKey,
              tokenA,
              tokenB,
              liquidityWei: removeLpWei.toString(),
              amountAWei: estRemoveAWei.toString(),
              amountBWei: estRemoveBWei.toString(),
              stable: stablePool,
              slippageBps,
              wallet: wallet.address,
              pairAddress: pool?.pairAddress,
            };

      const built = await fetchJson('/api/liquidity/build', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(body),
      });

      // Handle required ERC-20 / LP approvals
      for (const appReq of built.approvals || []) {
        const currentAllow = await readTokenAllowance(
          chainKey,
          { address: appReq.address, isNative: false },
          wallet.address,
          appReq.spender,
        );
        if (currentAllow < BigInt(appReq.amount)) {
          setTxState({ stage: 'approving', message: `Approve ${appReq.symbol} in your wallet…`, hash: '', tone: 'warn' });
          await sendApprovalTx(wallet.provider, appReq.address, appReq.spender, BigInt(appReq.amount));
        }
      }

      // Mandatory public-RPC dry-run simulation
      setTxState({ stage: 'simulating', message: 'Dry-run simulating transaction via public RPC…', hash: '', tone: 'warn' });
      const sim = await simulateTxOnRpc(chainKey, built.tx, wallet.address);
      if (!sim.ok) {
        throw new Error(`Dry-run blocked signature: ${sim.reason}`);
      }

      setTxState({ stage: 'signing', message: `Confirm ${action} liquidity in your wallet…`, hash: '', tone: 'warn' });
      const sent = await sendWalletTx(wallet.provider, built.tx);
      setTxState({ stage: 'confirming', message: 'Broadcasted. Waiting for on-chain confirmation…', hash: sent.hash, tone: 'warn' });
      await sent.wait();
      setTxState({
        stage: 'done',
        message: action === 'add' ? 'Liquidity deposited successfully ✓' : 'Liquidity withdrawn successfully ✓',
        hash: sent.hash,
        tone: 'ok',
      });
      loadPool();
    } catch (e) {
      setTxState({
        stage: 'error',
        message: String(e?.shortMessage || e?.reason || e?.message || 'Transaction cancelled').slice(0, 145),
        hash: '',
        tone: 'err',
      });
    }
  }

  return (
    <div className="workbench">
      {/* LEFT COLUMN: Custom Token Liquidity Action Core */}
      <div className="stack">
        <div className="card">
          <div className="card-header">
            <div>
              <div className="card-kicker">{chain.label} · {amm?.name || 'AMM Liquidity'}</div>
              <h1 className="page-h1">
                <Droplets size={20} style={{ color: 'var(--gold)' }} /> Custom Token Liquidity
              </h1>
            </div>
            <button
              type="button"
              className="btn-secondary"
              style={{ minHeight: 36, padding: '0 11px' }}
              onClick={loadPool}
              disabled={poolState.loading}
              aria-label="Refresh pool reserves"
            >
              <RefreshCw size={14} className={poolState.loading ? 'spinner' : ''} />
            </button>
          </div>

          {/* Smooth Add / Remove Segmented Toggle */}
          <div className="segmented" role="tablist" aria-label="Liquidity mode" style={{ marginBottom: 16 }}>
            <button
              type="button"
              role="tab"
              aria-selected={mode === 'add'}
              className={`seg-btn ${mode === 'add' ? 'active' : ''}`}
              onClick={() => onModeChange('add')}
            >
              <Plus size={14} style={{ verticalAlign: '-2px', marginRight: 5 }} />
              Add Liquidity
            </button>
            <button
              type="button"
              role="tab"
              aria-selected={mode === 'remove'}
              className={`seg-btn ${mode === 'remove' ? 'active' : ''}`}
              onClick={() => onModeChange('remove')}
            >
              <Minus size={14} style={{ verticalAlign: '-2px', marginRight: 5 }} />
              Remove Liquidity
            </button>
          </div>

          {/* Pair Selection Bar (Quick access to Chain & Slippage drawer too) */}
          <div className="fee-banner" style={{ marginBottom: 14 }}>
            <button
              type="button"
              onClick={onOpenDrawer}
              style={{ background: 'none', border: 'none', display: 'inline-flex', alignItems: 'center', gap: 7, padding: 0, fontSize: 12.5, fontWeight: 600 }}
            >
              <span className="chain-dot" style={{ background: chain.color }} />
              <span>{chain.label}</span>
              <Layers size={13} style={{ color: 'var(--muted)' }} />
            </button>
            <button
              type="button"
              onClick={onOpenDrawer}
              style={{ background: 'none', border: 'none', display: 'inline-flex', alignItems: 'center', gap: 6, padding: 0, fontSize: 12.5, color: 'var(--gold-bright)', fontWeight: 600 }}
            >
              <SlidersHorizontal size={13} />
              <span className="mono">{(slippageBps / 100).toFixed(2)}% slip</span>
            </button>
          </div>

          {mode === 'add' ? (
            <>
              {/* Token A Input Well */}
              <div className="token-well" style={{ marginBottom: 10 }}>
                <div className="well-top">
                  <span>Base / Quote Asset</span>
                  <span>
                    Bal:{' '}
                    <span className="mono">
                      {balances.a !== null ? fmtUnits(balances.a.toString(), tokenA.decimals, 5) : '—'}
                    </span>
                    {balances.a !== null && balances.a > 0n && (
                      <button type="button" className="max-btn" onClick={() => applyBalancePct('a', 100)}>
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
                    value={amountA}
                    onChange={(e) => handleAmountAChange(e.target.value)}
                    aria-label={`${tokenA.symbol} deposit amount`}
                  />
                  <button type="button" className="token-trigger" onClick={() => setPickerSide('a')}>
                    <span className="token-avatar" style={{ background: tokenHue(tokenA.symbol) }}>
                      {tokenA.symbol.slice(0, 2).toUpperCase()}
                    </span>
                    <span>{tokenA.symbol}</span>
                    <ChevronDown size={15} />
                  </button>
                </div>
              </div>

              {/* Token B (Custom Token) Input Well */}
              <div className="token-well" style={{ marginBottom: 14 }}>
                <div className="well-top">
                  <span>
                    Custom / Paired Asset{' '}
                    {tokenB.isCustom && <span className="badge badge-amber" style={{ marginLeft: 4 }}>Custom</span>}
                  </span>
                  <span>
                    Bal:{' '}
                    <span className="mono">
                      {balances.b !== null ? fmtUnits(balances.b.toString(), tokenB.decimals, 5) : '—'}
                    </span>
                    {balances.b !== null && balances.b > 0n && (
                      <button type="button" className="max-btn" onClick={() => applyBalancePct('b', 100)}>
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
                    value={amountB}
                    onChange={(e) => handleAmountBChange(e.target.value)}
                    aria-label={`${tokenB.symbol} deposit amount`}
                  />
                  <button type="button" className="token-trigger" onClick={() => setPickerSide('b')}>
                    <span className="token-avatar" style={{ background: tokenHue(tokenB.symbol) }}>
                      {tokenB.symbol.slice(0, 2).toUpperCase()}
                    </span>
                    <span>{tokenB.symbol}</span>
                    <ChevronDown size={15} />
                  </button>
                </div>
              </div>

              {/* Volatile / Stable Pool Type Toggle for Solidly AMMs (Base Aerodrome, Optimism/Ink Velodrome) */}
              {amm?.kind === 'solidly' && (
                <div className="fee-banner" style={{ marginBottom: 14 }}>
                  <span style={{ color: 'var(--text-soft)' }}>Pool Curve</span>
                  <div className="chip-row" style={{ gap: 6 }}>
                    <button
                      type="button"
                      className={`chip ${!stablePool ? 'active' : ''}`}
                      style={{ minHeight: 30, fontSize: 12 }}
                      onClick={() => setStablePool(false)}
                    >
                      Volatile (0.30%)
                    </button>
                    <button
                      type="button"
                      className={`chip ${stablePool ? 'active' : ''}`}
                      style={{ minHeight: 30, fontSize: 12 }}
                      onClick={() => setStablePool(true)}
                    >
                      Stable (0.05%)
                    </button>
                  </div>
                </div>
              )}

              {/* Position Preview */}
              <div className="token-well" style={{ marginBottom: 16 }}>
                <div className="kv-grid">
                  <span className="kv-k">Pool Status</span>
                  <span className="kv-v">
                    {poolState.loading ? (
                      'Reading factory…'
                    ) : pool?.exists ? (
                      <span className="badge badge-jade">Active Pool</span>
                    ) : (
                      <span className="badge badge-gold">New Custom Pair</span>
                    )}
                  </span>
                  <span className="kv-k">Price Ratio</span>
                  <span className="kv-v mono">{spotPriceText}</span>
                  <span className="kv-k">Est. Pool Share</span>
                  <span className="kv-v mono">{estSharePct}</span>
                  <span className="kv-k">Slippage Protection</span>
                  <span className="kv-v mono">{(slippageBps / 100).toFixed(2)}% max</span>
                </div>
              </div>

              <button
                type="button"
                className="btn-primary"
                disabled={
                  !amtAWei ||
                  !amtBWei ||
                  tokenA.symbol === tokenB.symbol ||
                  ['building', 'approving', 'simulating', 'signing', 'confirming'].includes(txState.stage)
                }
                onClick={() => executeLiquidity('add')}
              >
                {['building', 'approving', 'simulating', 'signing', 'confirming'].includes(txState.stage) && (
                  <span className="spinner" />
                )}
                {!wallet.address || wallet.isWatchOnly
                  ? 'Connect Wallet to Supply Liquidity'
                  : !amtAWei || !amtBWei
                    ? 'Enter Deposit Amounts'
                    : pool?.exists
                      ? `Supply ${tokenA.symbol} + ${tokenB.symbol}`
                      : `Initialize & Supply ${tokenA.symbol}/${tokenB.symbol}`}
              </button>
            </>
          ) : (
            /* REMOVE LIQUIDITY MODE */
            <>
              <div className="token-well" style={{ marginBottom: 14 }}>
                <div className="well-top">
                  <span>Selected Pair</span>
                  <span className="mono">
                    LP Balance: {fmtUnits(userLpWei.toString(), 18, 6)}
                  </span>
                </div>
                <div style={{ display: 'flex', gap: 10, justifyContent: 'space-between', alignItems: 'center' }}>
                  <button type="button" className="token-trigger" onClick={() => setPickerSide('a')}>
                    <span className="token-avatar" style={{ background: tokenHue(tokenA.symbol) }}>
                      {tokenA.symbol.slice(0, 2).toUpperCase()}
                    </span>
                    {tokenA.symbol}
                    <ChevronDown size={14} />
                  </button>
                  <span style={{ color: 'var(--muted)', fontWeight: 700 }}>/</span>
                  <button type="button" className="token-trigger" onClick={() => setPickerSide('b')}>
                    <span className="token-avatar" style={{ background: tokenHue(tokenB.symbol) }}>
                      {tokenB.symbol.slice(0, 2).toUpperCase()}
                    </span>
                    {tokenB.symbol}
                    <ChevronDown size={14} />
                  </button>
                </div>
              </div>

              <div className="token-well" style={{ marginBottom: 14 }}>
                <div className="well-top">
                  <span>Withdrawal Amount</span>
                  <strong className="mono" style={{ fontSize: 22, color: 'var(--gold-bright)' }}>
                    {removePct}%
                  </strong>
                </div>
                <input
                  type="range"
                  min="1"
                  max="100"
                  value={removePct}
                  onChange={(e) => setRemovePct(Number(e.target.value))}
                  className="range-slider"
                  aria-label="Percentage of liquidity to remove"
                  style={{ margin: '10px 0 14px' }}
                />
                <div className="segmented">
                  {QUICK_PCTS.map((p) => (
                    <button
                      key={p}
                      type="button"
                      className={`seg-btn ${removePct === p ? 'active' : ''}`}
                      onClick={() => setRemovePct(p)}
                    >
                      {p}%
                    </button>
                  ))}
                </div>
              </div>

              <div className="token-well" style={{ marginBottom: 16 }}>
                <div className="kv-grid">
                  <span className="kv-k">Estimated {tokenA.symbol} returned</span>
                  <span className="kv-v mono">{fmtUnits(estRemoveAWei.toString(), tokenA.decimals, 6)}</span>
                  <span className="kv-k">Estimated {tokenB.symbol} returned</span>
                  <span className="kv-v mono">{fmtUnits(estRemoveBWei.toString(), tokenB.decimals, 6)}</span>
                  <span className="kv-k">LP tokens burned</span>
                  <span className="kv-v mono">{fmtUnits(removeLpWei.toString(), 18, 6)}</span>
                </div>
              </div>

              <button
                type="button"
                className="btn-primary"
                disabled={
                  (wallet.address && !wallet.isWatchOnly && removeLpWei <= 0n) ||
                  ['building', 'approving', 'simulating', 'signing', 'confirming'].includes(txState.stage)
                }
                onClick={() => executeLiquidity('remove')}
              >
                {!wallet.address || wallet.isWatchOnly
                  ? 'Connect Wallet to Withdraw'
                  : removeLpWei <= 0n
                    ? 'No LP Position Found for Pair'
                    : `Remove ${removePct}% Liquidity`}
              </button>
            </>
          )}

          {txState.message && (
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
                    : txState.tone === 'err'
                      ? 'var(--vermilion-dim)'
                      : 'var(--amber-dim)',
                color:
                  txState.tone === 'ok'
                    ? 'var(--jade)'
                    : txState.tone === 'err'
                      ? '#f48c86'
                      : '#f7c852',
              }}
            >
              {txState.message}
              {txState.hash && (
                <a
                  href={`${chain.explorer}/tx/${txState.hash}`}
                  target="_blank"
                  rel="noreferrer"
                  style={{ display: 'inline-flex', alignItems: 'center', gap: 4, marginLeft: 8 }}
                >
                  Explorer <ExternalLink size={12} />
                </a>
              )}
            </div>
          )}
        </div>

        {/* Non-Custodial Guardrails */}
        <div className="card">
          <div className="card-header" style={{ marginBottom: 10 }}>
            <h2 className="card-title" style={{ fontSize: 14.5 }}>
              <ShieldCheck size={16} style={{ color: 'var(--jade)' }} /> Liquidity Safety Checks
            </h2>
            <span className="badge badge-jade">Dry-Run First</span>
          </div>
          <div className="safety-list">
            <div className="safety-item ok">
              <CheckCircle2 size={15} style={{ color: 'var(--jade)', flex: 'none' }} />
              <span>On-chain ERC-20 bytecode, symbol &amp; decimals verified before deposit</span>
            </div>
            <div className="safety-item ok">
              <CheckCircle2 size={15} style={{ color: 'var(--jade)', flex: 'none' }} />
              <span>Public RPC `eth_call` dry-run guards every add/remove liquidity signature</span>
            </div>
            <div className="safety-item ok">
              <CheckCircle2 size={15} style={{ color: 'var(--jade)', flex: 'none' }} />
              <span>Slippage bounds ({(slippageBps / 100).toFixed(2)}%) applied to both `amountAMin` &amp; `amountBMin`</span>
            </div>
          </div>
        </div>
      </div>

      {/* RIGHT COLUMN: Custom ERC-20 Importer + Live Pool Telemetry & Discovery */}
      <div className="stack">
        {/* Inline Custom Token Importer */}
        <div className="card">
          <div className="card-header" style={{ marginBottom: 10 }}>
            <div>
              <div className="card-kicker">Any ERC-20 Contract on {chain.label}</div>
              <h2 className="card-title">Import Custom Token</h2>
            </div>
            <span className="badge badge-gold">{chainCustomTokens.length} saved</span>
          </div>

          <form onSubmit={inspectCustomToken} style={{ display: 'flex', gap: 8, flexWrap: 'wrap', marginBottom: 10 }}>
            <input
              ref={importInputRef}
              id="custom-token-address"
              className="search-input mono"
              style={{ flex: 1, minWidth: 210 }}
              type="text"
              placeholder={`Paste 0x ERC-20 address on ${chain.label}…`}
              value={importAddr}
              onChange={(e) => setImportAddr(e.target.value)}
              aria-label="Custom ERC-20 contract address"
            />
            <button type="submit" className="btn-secondary" disabled={importState.loading}>
              {importState.loading ? <span className="spinner" /> : 'Verify On-Chain'}
            </button>
          </form>

          {importState.error && (
            <div role="alert" className="badge badge-red" style={{ padding: '8px 12px', borderRadius: 10, marginBottom: 10 }}>
              {importState.error}
            </div>
          )}

          {importState.preview && (
            <div className="token-well" style={{ marginBottom: 10 }}>
              <div className="well-top">
                <span style={{ display: 'inline-flex', alignItems: 'center', gap: 6, color: 'var(--gold-bright)' }}>
                  <ShieldAlert size={14} />
                  {importState.preview.verified ? 'Verified Token Contract' : 'Custom / Unverified Token'}
                </span>
                <a href={importState.preview.explorerUrl} target="_blank" rel="noreferrer" style={{ display: 'inline-flex', alignItems: 'center', gap: 4 }}>
                  Explorer <ExternalLink size={11} />
                </a>
              </div>
              <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 12, flexWrap: 'wrap' }}>
                <div>
                  <strong style={{ fontSize: 15.5 }}>{importState.preview.symbol}</strong>
                  <span style={{ marginLeft: 8, fontSize: 13, color: 'var(--text-soft)' }}>{importState.preview.name}</span>
                  <div className="mono" style={{ fontSize: 11.5, color: 'var(--muted)', marginTop: 2 }}>
                    {shortAddr(importState.preview.address)} · {importState.preview.decimals} decimals
                    {importState.preview.totalSupply
                      ? ` · Supply ${fmtUnits(importState.preview.totalSupply, importState.preview.decimals, 0)}`
                      : ''}
                  </div>
                </div>
                <button type="button" className="btn-primary" style={{ width: 'auto', minHeight: 38, padding: '0 16px' }} onClick={confirmImportCustom}>
                  <Plus size={14} /> Pair in Liquidity
                </button>
              </div>
            </div>
          )}

          {/* Saved Custom Tokens Watchlist */}
          {chainCustomTokens.length > 0 && (
            <div className="chip-row" style={{ marginTop: 6 }}>
              {chainCustomTokens.map((ct) => (
                <div key={ct.address} className="chip" style={{ paddingRight: 6 }}>
                  <button
                    type="button"
                    style={{ background: 'none', border: 'none', padding: 0, display: 'inline-flex', alignItems: 'center', gap: 6 }}
                    onClick={() => setSymbolB(ct.symbol)}
                  >
                    <span className="token-avatar" style={{ width: 18, height: 18, fontSize: 9, background: tokenHue(ct.symbol) }}>
                      {ct.symbol.slice(0, 2)}
                    </span>
                    <strong>{ct.symbol}</strong>
                    <span className="mono" style={{ fontSize: 10.5, color: 'var(--muted)' }}>{shortAddr(ct.address)}</span>
                  </button>
                  <button
                    type="button"
                    aria-label={`Remove ${ct.symbol}`}
                    onClick={() => onRemoveCustomToken(chainKey, ct.address)}
                    style={{ background: 'none', border: 'none', color: 'var(--muted)', padding: '2px 4px', display: 'grid', placeItems: 'center' }}
                  >
                    <Trash2 size={12} />
                  </button>
                </div>
              ))}
            </div>
          )}
        </div>

        {/* Live On-Chain Pool Reserves Card */}
        <div className="card">
          <div className="card-header" style={{ marginBottom: 12 }}>
            <div>
              <div className="card-kicker">On-Chain Factory Reserves</div>
              <h2 className="card-title">
                {tokenA.symbol} / {tokenB.symbol} Pool Telemetry
              </h2>
            </div>
            {pool?.explorerUrl && (
              <a href={pool.explorerUrl} target="_blank" rel="noreferrer" className="btn-secondary" style={{ minHeight: 34, padding: '0 10px', fontSize: 12 }}>
                Pair <ExternalLink size={12} />
              </a>
            )}
          </div>

          <div className="kv-grid">
            <span className="kv-k">AMM Router</span>
            <span className="kv-v">{amm?.name || '—'}</span>
            <span className="kv-k">Pair Contract</span>
            <span className="kv-v mono">{pool?.pairAddress ? shortAddr(pool.pairAddress) : 'Not deployed yet'}</span>
            <span className="kv-k">{tokenA.symbol} Reserve</span>
            <span className="kv-v mono">
              {pool?.exists ? fmtUnits(pool.reserveA, tokenA.decimals, 4) : '0'}
            </span>
            <span className="kv-k">{tokenB.symbol} Reserve</span>
            <span className="kv-v mono">
              {pool?.exists ? fmtUnits(pool.reserveB, tokenB.decimals, 4) : '0'}
            </span>
            <span className="kv-k">LP Total Supply</span>
            <span className="kv-v mono">
              {pool?.exists ? fmtUnits(pool.totalSupply, 18, 4) : '0'}
            </span>
          </div>
        </div>

        {/* Discovered Live Pools Table for Custom Token (GeckoTerminal) */}
        <div className="card">
          <div className="card-header" style={{ marginBottom: 10 }}>
            <div>
              <div className="card-kicker">Live On-Chain Market Depth</div>
              <h2 className="card-title">Active Pools for {tokenB.symbol}</h2>
            </div>
            <span className="badge badge-slate">{discoveredPools.length} found</span>
          </div>

          <div className="table-wrapper" tabIndex={0} role="region" aria-label={`Discovered pools for ${tokenB.symbol}`}>
            <table className="data-table stackable">
              <thead>
                <tr>
                  <th scope="col">Pool / DEX</th>
                  <th scope="col" className="num-col">TVL</th>
                  <th scope="col" className="num-col">24h Vol</th>
                  <th scope="col" className="num-col">24h</th>
                </tr>
              </thead>
              <tbody>
                {poolState.loading && discoveredPools.length === 0 ? (
                  <tr>
                    <td colSpan={4} style={{ textAlign: 'center', color: 'var(--muted)', padding: 22 }}>
                      Scanning {chain.label} pools for {tokenB.symbol}…
                    </td>
                  </tr>
                ) : discoveredPools.length === 0 ? (
                  <tr>
                    <td colSpan={4} style={{ textAlign: 'center', color: 'var(--muted)', padding: 22 }}>
                      No indexed pools found yet for {tokenB.symbol} on {chain.label}. You can seed the initial pool on the left.
                    </td>
                  </tr>
                ) : (
                  discoveredPools.map((p) => (
                    <tr key={p.id}>
                      <th scope="row">
                        <div style={{ fontWeight: 700 }}>{p.name}</div>
                        <div style={{ fontSize: 11, color: 'var(--muted)', fontWeight: 400 }}>
                          {p.dex}
                          {p.explorerUrl && (
                            <>
                              {' · '}
                              <a href={p.explorerUrl} target="_blank" rel="noreferrer">
                                {shortAddr(p.address)}
                              </a>
                            </>
                          )}
                        </div>
                      </th>
                      <td data-label="TVL" className="num-col">
                        {fmtUsd(p.reserveUsd)}
                      </td>
                      <td data-label="24h Vol" className="num-col">
                        {fmtUsd(p.volume24hUsd)}
                      </td>
                      <td data-label="24h" className="num-col">
                        <span className={p.priceChange24h >= 0 ? 'macro-up' : 'macro-down'}>
                          {Number.isFinite(p.priceChange24h)
                            ? `${p.priceChange24h >= 0 ? '+' : ''}${p.priceChange24h.toFixed(1)}%`
                            : '—'}
                        </span>
                      </td>
                    </tr>
                  ))
                )}
              </tbody>
            </table>
          </div>
        </div>
      </div>

      {/* Native Token Picker with Custom ERC-20 Auto-Import */}
      <TokenDialog
        open={Boolean(pickerSide)}
        onClose={() => setPickerSide(null)}
        title={pickerSide === 'a' ? 'Select Base / Quote Asset' : 'Select or Import Custom Token'}
        chain={chain}
        tokens={allTokens}
        selectedSymbol={pickerSide === 'a' ? tokenA.symbol : tokenB.symbol}
        onImportCustomToken={(tok) => onImportCustomToken(chainKey, tok)}
        onSelect={(sym) => {
          if (pickerSide === 'a') {
            if (sym === tokenB.symbol) setSymbolB(tokenA.symbol);
            setSymbolA(sym);
          } else {
            if (sym === tokenA.symbol) setSymbolA(tokenB.symbol);
            setSymbolB(sym);
          }
        }}
      />
    </div>
  );
}
