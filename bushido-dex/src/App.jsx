import React, { useCallback, useEffect, useRef, useState } from 'react';
import {
  Droplets,
  ArrowLeftRight,
  GitFork,
  Shield,
  BarChart3,
  Bot,
  Gift,
  Wallet,
  Eye,
  Menu,
  SlidersHorizontal,
  ExternalLink,
} from 'lucide-react';
import { CHAINS } from './dex/chains.js';
import { DOJO } from './dojo/dojo-core.js';
import { shortAddr } from './lib/format.js';
import { fetchJson } from './lib/api.js';
import { connectInjectedProvider, discoverWallets } from './lib/wallet.js';
import WalletDialog from './components/WalletDialog.jsx';
import ControlDrawer from './components/ControlDrawer.jsx';
import LiquidityView from './components/LiquidityView.jsx';
import SwapView from './components/SwapView.jsx';
import BridgeView from './components/BridgeView.jsx';
import BushidoView from './components/BushidoView.jsx';
import IntelView from './components/IntelView.jsx';
import AgentView from './components/AgentView.jsx';
import RewardsView from './components/RewardsView.jsx';

const TABS = [
  { id: 'liquidity', label: 'Liquidity', icon: Droplets },
  { id: 'swap', label: 'Swap', icon: ArrowLeftRight },
  { id: 'bridge', label: 'Bridge', icon: GitFork },
  { id: 'bushido', label: 'Bushido', icon: Shield },
  { id: 'intel', label: 'Intel', icon: BarChart3 },
  { id: 'agent', label: 'Agent', icon: Bot, badge: '8004' },
  { id: 'rewards', label: 'Rewards', icon: Gift },
];

const CUSTOM_TOKENS_KEY = 'bushido.customTokens.v1';

function loadSavedCustomTokens() {
  try {
    const raw = localStorage.getItem(CUSTOM_TOKENS_KEY);
    return raw ? JSON.parse(raw) : {};
  } catch {
    return {};
  }
}

function initialTab() {
  const hash = window.location.hash.replace('#', '').toLowerCase();
  return TABS.some((t) => t.id === hash) ? hash : 'liquidity';
}

export default function App() {
  const [activeTab, setActiveTab] = useState(initialTab);
  const [chainKey, setChainKey] = useState('base');
  const [slippageBps, setSlippageBps] = useState(50);
  const [liquidityMode, setLiquidityMode] = useState('add');
  const [focusImportSignal, setFocusImportSignal] = useState(0);
  const [customTokens, setCustomTokens] = useState(loadSavedCustomTokens);

  const [drawerOpen, setDrawerOpen] = useState(false);
  const [walletOpen, setWalletOpen] = useState(false);
  const [discoveredWallets, setDiscoveredWallets] = useState([]);
  const [wallet, setWallet] = useState({
    address: '',
    chainId: 8453,
    provider: null,
    name: '',
    isWatchOnly: false,
  });
  const [serverKeys, setServerKeys] = useState({});
  const [macro, setMacro] = useState(null);
  const [swapPrefill, setSwapPrefill] = useState(null);
  const tabRefs = useRef({});

  // EIP-6963 wallet discovery
  useEffect(() => discoverWallets(setDiscoveredWallets), []);

  // Load server health + live 5-market Coinbase macro regime feed
  useEffect(() => {
    fetchJson('/api/health')
      .then((j) => setServerKeys(j.keys || {}))
      .catch(() => {});

    fetchJson('/api/macro')
      .then((j) => setMacro(j))
      .catch(() => {});
  }, []);

  // Persist custom tokens per chain
  useEffect(() => {
    try {
      localStorage.setItem(CUSTOM_TOKENS_KEY, JSON.stringify(customTokens));
    } catch {
      /* ignore storage errors */
    }
  }, [customTokens]);

  // Hash navigation sync
  useEffect(() => {
    const onHash = () => setActiveTab(initialTab());
    window.addEventListener('hashchange', onHash);
    return () => window.removeEventListener('hashchange', onHash);
  }, []);

  const selectTab = useCallback((id) => {
    setActiveTab(id);
    window.history.replaceState(null, '', `#${id}`);
    tabRefs.current[id]?.scrollIntoView({ block: 'nearest', inline: 'nearest' });
  }, []);

  const handleTabKeyDown = (e, idx) => {
    if (e.key === 'ArrowRight') {
      e.preventDefault();
      const next = TABS[(idx + 1) % TABS.length];
      selectTab(next.id);
      tabRefs.current[next.id]?.focus();
    } else if (e.key === 'ArrowLeft') {
      e.preventDefault();
      const prev = TABS[(idx - 1 + TABS.length) % TABS.length];
      selectTab(prev.id);
      tabRefs.current[prev.id]?.focus();
    }
  };

  const handleImportCustomToken = useCallback((targetChainKey, tok) => {
    setCustomTokens((prev) => {
      const list = prev[targetChainKey] || [];
      if (list.some((x) => x.address.toLowerCase() === tok.address.toLowerCase())) return prev;
      return {
        ...prev,
        [targetChainKey]: [{ ...tok, isCustom: true }, ...list],
      };
    });
  }, []);

  const handleRemoveCustomToken = useCallback((targetChainKey, address) => {
    setCustomTokens((prev) => ({
      ...prev,
      [targetChainKey]: (prev[targetChainKey] || []).filter(
        (x) => x.address.toLowerCase() !== address.toLowerCase(),
      ),
    }));
  }, []);

  const handleLiquidityDrawerAction = useCallback(
    (action) => {
      selectTab('liquidity');
      if (action === 'add' || action === 'remove') {
        setLiquidityMode(action);
      } else if (action === 'import') {
        setLiquidityMode('add');
        setFocusImportSignal((n) => n + 1);
      }
    },
    [selectTab],
  );

  const handleConnectWallet = async (w) => {
    const res = await connectInjectedProvider(w.provider);
    setWallet({
      address: res.address,
      chainId: res.chainId,
      provider: res.provider,
      name: w.name,
      isWatchOnly: false,
    });
    w.provider.on?.('accountsChanged', (accs) => {
      if (!accs?.length) {
        setWallet({ address: '', chainId: 8453, provider: null, name: '', isWatchOnly: false });
      } else {
        setWallet((prev) => ({ ...prev, address: accs[0] }));
      }
    });
    w.provider.on?.('chainChanged', (hex) => {
      setWallet((prev) => ({ ...prev, chainId: parseInt(hex, 16) }));
    });
  };

  const handleWatchAddress = (address) => {
    setWallet({ address, chainId: 8453, provider: null, name: 'Watch Only', isWatchOnly: true });
  };

  const handleDisconnect = () => {
    setWallet({ address: '', chainId: 8453, provider: null, name: '', isWatchOnly: false });
  };

  const activeChain = CHAINS[chainKey];
  const regimeClass =
    macro?.regime === 'RISK-ON' ? 'risk-on' : macro?.regime === 'RISK-OFF' ? 'risk-off' : 'neutral';

  return (
    <div className="app-shell">
      {/* Live 5-Market Coinbase Macro Regime Strip */}
      <div className="macro-strip" aria-label="Live market regime">
        <div className="macro-strip-inner">
          <span className={`regime-pill ${regimeClass}`}>
            {macro?.regime || 'MARKET REGIME'}
            {macro?.regimeScore != null ? ` ${macro.regimeScore > 0 ? '+' : ''}${macro.regimeScore}` : ''}
          </span>
          {(macro?.factors || []).map((f, i) => (
            <React.Fragment key={f.id}>
              {i > 0 && <span className="macro-sep" aria-hidden="true" />}
              <span className="macro-factor mono">
                <strong>{f.symbol}</strong>
                {f.available ? (
                  <>
                    <span>${Number(f.last).toLocaleString(undefined, { maximumFractionDigits: f.last < 1 ? 5 : 2 })}</span>
                    <span className={f.change1dPct >= 0 ? 'macro-up' : 'macro-down'}>
                      {f.change1dPct >= 0 ? '+' : ''}
                      {Number(f.change1dPct).toFixed(1)}%
                    </span>
                  </>
                ) : (
                  <span style={{ color: 'var(--muted)' }}>—</span>
                )}
              </span>
            </React.Fragment>
          ))}
        </div>
      </div>

      {/* Persistent Sticky Top Navigation */}
      <header className="topbar">
        <div className="topbar-inner">
          <div className="brand">
            <div className="brand-mark" aria-hidden="true">
              <svg width="22" height="22" viewBox="0 0 24 24" fill="none">
                <path d="M2.5 6.5h19M4.5 10.5h15M7 6.5v13M17 6.5v13" stroke="#d8ab6e" strokeWidth="2.1" strokeLinecap="round" />
                <path d="M3 4.5c5.5 1.8 12.5 1.8 18 0" stroke="#de524a" strokeWidth="2.1" strokeLinecap="round" />
              </svg>
            </div>
            <div style={{ minWidth: 0 }}>
              <div className="brand-title">
                <span className="brand-name">BUSHIDO</span>
                <span className="brand-kanji">武士道</span>
              </div>
              <div className="brand-sub">Custom Liquidity &amp; Multi-Chain DEX</div>
            </div>
          </div>

          {/* Single-Row Accessible Tablist */}
          <nav className="nav-tabs" role="tablist" aria-label="Bushido DEX Views">
            {TABS.map((t, idx) => {
              const Icon = t.icon;
              const selected = activeTab === t.id;
              return (
                <button
                  key={t.id}
                  ref={(el) => {
                    tabRefs.current[t.id] = el;
                  }}
                  id={`tab-${t.id}`}
                  type="button"
                  role="tab"
                  className="nav-tab"
                  aria-selected={selected}
                  tabIndex={selected ? 0 : -1}
                  onClick={() => selectTab(t.id)}
                  onKeyDown={(e) => handleTabKeyDown(e, idx)}
                >
                  <Icon size={15} aria-hidden="true" />
                  <span>{t.label}</span>
                  {t.badge && <span className="nav-tab-badge">{t.badge}</span>}
                </button>
              );
            })}
          </nav>

          {/* Top-Right Controls: Active Chain/Slippage Quick Pill + Single Connect + Hamburger Menu */}
          <div className="topbar-right">
            <button
              type="button"
              className="quick-meta-pill"
              onClick={() => setDrawerOpen(true)}
              aria-label={`Active chain ${activeChain?.label} and slippage ${(slippageBps / 100).toFixed(1)}%. Open menu.`}
            >
              <span className="chain-dot" style={{ background: activeChain?.color }} />
              <span>{activeChain?.label}</span>
              <span className="macro-sep" />
              <SlidersHorizontal size={12} style={{ color: 'var(--gold)' }} />
              <span className="mono">{(slippageBps / 100).toFixed(1)}%</span>
            </button>

            <button
              type="button"
              id="connect-wallet-btn"
              className={`btn-connect ${wallet.address ? 'connected' : ''}`}
              onClick={() => setWalletOpen(true)}
            >
              {wallet.address ? (
                <>
                  <span className={`status-dot ${wallet.isWatchOnly ? 'watch' : ''}`} />
                  {wallet.isWatchOnly ? <Eye size={14} /> : null}
                  <span className="mono">{shortAddr(wallet.address)}</span>
                </>
              ) : (
                <>
                  <Wallet size={15} />
                  <span>Connect</span>
                </>
              )}
            </button>

            <button
              type="button"
              id="control-drawer-open"
              className="hamburger-btn"
              aria-label="Open Liquidity, Chain, and Slippage menu"
              aria-expanded={drawerOpen}
              aria-controls="bushido-control-drawer"
              onClick={() => setDrawerOpen(true)}
            >
              <Menu size={19} aria-hidden="true" />
            </button>
          </div>
        </div>
      </header>

      {/* Main Content: State-preserving panels */}
      <main className="main-content">
        <section role="tabpanel" aria-labelledby="tab-liquidity" className="tab-panel" hidden={activeTab !== 'liquidity'}>
          <LiquidityView
            wallet={wallet}
            chainKey={chainKey}
            slippageBps={slippageBps}
            mode={liquidityMode}
            onModeChange={setLiquidityMode}
            customTokens={customTokens}
            onImportCustomToken={handleImportCustomToken}
            onRemoveCustomToken={handleRemoveCustomToken}
            focusImportSignal={focusImportSignal}
            onOpenConnect={() => setWalletOpen(true)}
            onOpenDrawer={() => setDrawerOpen(true)}
          />
        </section>

        <section role="tabpanel" aria-labelledby="tab-swap" className="tab-panel" hidden={activeTab !== 'swap'}>
          <SwapView
            wallet={wallet}
            chainKey={chainKey}
            onChainChange={setChainKey}
            slippageBps={slippageBps}
            onSlippageChange={setSlippageBps}
            customTokens={customTokens}
            onImportCustomToken={handleImportCustomToken}
            serverKeys={serverKeys}
            prefill={swapPrefill}
            onClearPrefill={() => setSwapPrefill(null)}
            onOpenConnect={() => setWalletOpen(true)}
            onOpenDrawer={() => setDrawerOpen(true)}
          />
        </section>

        <section role="tabpanel" aria-labelledby="tab-bridge" className="tab-panel" hidden={activeTab !== 'bridge'}>
          <BridgeView wallet={wallet} onOpenConnect={() => setWalletOpen(true)} />
        </section>

        <section role="tabpanel" aria-labelledby="tab-bushido" className="tab-panel" hidden={activeTab !== 'bushido'}>
          <BushidoView wallet={wallet} onOpenConnect={() => setWalletOpen(true)} />
        </section>

        <section role="tabpanel" aria-labelledby="tab-intel" className="tab-panel" hidden={activeTab !== 'intel'}>
          <IntelView />
        </section>

        <section role="tabpanel" aria-labelledby="tab-agent" className="tab-panel" hidden={activeTab !== 'agent'}>
          <AgentView
            wallet={wallet}
            macro={macro}
            onOpenConnect={() => setWalletOpen(true)}
            onOpenInSwap={(pf) => {
              if (pf?.chainKey) setChainKey(pf.chainKey);
              setSwapPrefill(pf);
              selectTab('swap');
            }}
          />
        </section>

        <section role="tabpanel" aria-labelledby="tab-rewards" className="tab-panel" hidden={activeTab !== 'rewards'}>
          <RewardsView wallet={wallet} onOpenConnect={() => setWalletOpen(true)} />
        </section>
      </main>

      <footer className="app-footer">
        <div className="app-footer-inner">
          <span>
            Bushido DEX · Non-custodial custom liquidity &amp; multi-chain routing · Transparent 0.25% fee (≤ 1% cap)
          </span>
          <div style={{ display: 'flex', gap: 16, flexWrap: 'wrap' }}>
            <a href={`https://monadscan.com/address/${DOJO.pass}`} target="_blank" rel="noreferrer" style={{ display: 'inline-flex', alignItems: 'center', gap: 4 }}>
              Monad Dojo <ExternalLink size={11} />
            </a>
            <a href={`https://basescan.org/address/${DOJO.basePass.address}`} target="_blank" rel="noreferrer" style={{ display: 'inline-flex', alignItems: 'center', gap: 4 }}>
              Base Pass <ExternalLink size={11} />
            </a>
            <a href="https://www.8004scan.io/agents/base/1219431" target="_blank" rel="noreferrer" style={{ display: 'inline-flex', alignItems: 'center', gap: 4 }}>
              Agent #1219431 <ExternalLink size={11} />
            </a>
          </div>
        </div>
      </footer>

      <ControlDrawer
        open={drawerOpen}
        onClose={() => setDrawerOpen(false)}
        activeTab={activeTab}
        onSelectTab={selectTab}
        liquidityMode={liquidityMode}
        onSelectLiquidityAction={handleLiquidityDrawerAction}
        chainKey={chainKey}
        onSelectChain={setChainKey}
        slippageBps={slippageBps}
        onChangeSlippage={setSlippageBps}
      />

      <WalletDialog
        open={walletOpen}
        onClose={() => setWalletOpen(false)}
        wallets={discoveredWallets}
        connectedAddress={wallet.address}
        walletName={wallet.name}
        chainId={wallet.chainId}
        isWatchOnly={wallet.isWatchOnly}
        onConnectWallet={handleConnectWallet}
        onWatchAddress={handleWatchAddress}
        onDisconnect={handleDisconnect}
      />
    </div>
  );
}
