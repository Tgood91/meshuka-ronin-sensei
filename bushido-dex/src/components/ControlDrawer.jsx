import React, { useCallback, useEffect, useRef, useState } from 'react';
import {
  X,
  Droplets,
  Layers,
  SlidersHorizontal,
  Plus,
  Minus,
  Search,
  Check,
  ArrowLeftRight,
  GitFork,
  Shield,
  BarChart3,
  Bot,
  Gift,
} from 'lucide-react';
import { CHAINS } from '../dex/chains.js';

const CHAIN_LIST = Object.values(CHAINS);
const SLIPPAGE_PRESETS = [
  { label: '0.1%', bps: 10 },
  { label: '0.5%', bps: 50 },
  { label: '1.0%', bps: 100 },
];

const EXTRA_VIEWS = [
  { id: 'swap', label: 'Swap', icon: ArrowLeftRight },
  { id: 'bridge', label: 'Bridge', icon: GitFork },
  { id: 'bushido', label: 'Dojo', icon: Shield },
  { id: 'intel', label: 'Intel', icon: BarChart3 },
  { id: 'agent', label: 'Agent', icon: Bot },
  { id: 'rewards', label: 'Rewards', icon: Gift },
];

export default function ControlDrawer({
  open,
  onClose,
  activeTab,
  onSelectTab,
  liquidityMode,
  onSelectLiquidityAction,
  chainKey,
  onSelectChain,
  slippageBps,
  onChangeSlippage,
}) {
  const dialogRef = useRef(null);
  const scrollerRef = useRef(null);
  const sheetRef = useRef(null);
  const isClosingRef = useRef(false);
  const [customSlip, setCustomSlip] = useState((slippageBps / 100).toString());

  useEffect(() => {
    setCustomSlip((slippageBps / 100).toString());
  }, [slippageBps]);

  const smoothClose = useCallback(() => {
    const dialog = dialogRef.current;
    const scroller = scrollerRef.current;
    if (!dialog || !dialog.open) return;
    if (!scroller) {
      dialog.close();
      return;
    }
    isClosingRef.current = true;
    scroller.scrollTo({ left: 0, behavior: 'auto' });
    // Safety net in case scroll event / observer settles immediately under reduced motion
    setTimeout(() => {
      if (isClosingRef.current && dialog.open && scroller.scrollLeft <= 2) {
        isClosingRef.current = false;
        dialog.close();
      }
    }, 340);
  }, []);

  // Open & slide in from right edge via scroll-snap (Modern Web Guidance navigation-drawer)
  useEffect(() => {
    const dialog = dialogRef.current;
    const scroller = scrollerRef.current;
    const sheet = sheetRef.current;
    if (!dialog || !scroller || !sheet) return;

    if (open && !dialog.open) {
      isClosingRef.current = false;
      dialog.showModal();
      const slideIn = async () => {
        if (!CSS.supports('scroll-initial-target', 'nearest')) {
          scroller.scrollTo({ left: 0, behavior: 'instant' });
          await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));
        }
        scroller.scrollTo({ left: scroller.scrollWidth, behavior: 'auto' });
      };
      slideIn();
    } else if (!open && dialog.open) {
      smoothClose();
    }
  }, [open, smoothClose]);

  // IntersectionObserver + scroll backdrop fallback
  useEffect(() => {
    const dialog = dialogRef.current;
    const scroller = scrollerRef.current;
    const sheet = sheetRef.current;
    if (!dialog || !scroller || !sheet) return;

    const visibleThreshold = 1 / Math.max(window.innerWidth, 320);
    const observer = new IntersectionObserver(
      (entries) => {
        const entry = entries.at(-1);
        if (!entry) return;
        if (entry.intersectionRatio < visibleThreshold && dialog.open && isClosingRef.current) {
          isClosingRef.current = false;
          dialog.close();
        }
      },
      { root: dialog, threshold: [visibleThreshold, 1] },
    );
    observer.observe(sheet);

    let onScroll = null;
    if (!CSS.supports('animation-timeline', 'scroll()')) {
      onScroll = () => {
        const maxScroll = Math.max(1, sheet.offsetWidth);
        const ratio = Math.min(1, Math.max(0, scroller.scrollLeft / maxScroll));
        dialog.style.setProperty('--drawer-backdrop', String(ratio));
      };
      scroller.addEventListener('scroll', onScroll, { passive: true });
    }

    return () => {
      observer.disconnect();
      if (onScroll) scroller.removeEventListener('scroll', onScroll);
    };
  }, []);

  const handleCustomSlipChange = (val) => {
    setCustomSlip(val);
    const n = parseFloat(val);
    if (Number.isFinite(n) && n >= 0.05 && n <= 1.0) {
      onChangeSlippage(Math.round(n * 100));
    }
  };

  return (
    <dialog
      ref={dialogRef}
      id="bushido-control-drawer"
      className="ControlDrawer"
      aria-labelledby="drawer-heading"
      onCancel={(e) => {
        if (e.cancelable) {
          e.preventDefault();
          smoothClose();
        }
      }}
      onClose={() => {
        isClosingRef.current = false;
        onClose();
      }}
      onClick={(e) => {
        if (sheetRef.current && !sheetRef.current.contains(e.target)) {
          smoothClose();
        }
      }}
    >
      <div ref={scrollerRef} className="ControlDrawer-scroller">
        <div className="ControlDrawer-spacer" aria-hidden="true" />
        <nav ref={sheetRef} className="ControlDrawer-sheet" aria-label="Primary controls">
          <div className="drawer-header">
            <div>
              <div className="card-kicker" style={{ marginBottom: 0 }}>Controls</div>
              <h1 id="drawer-heading" style={{ fontSize: 16, margin: 0, fontWeight: 700 }}>
                Liquidity · Chain · Slippage
              </h1>
            </div>
            <button
              type="button"
              id="drawer-close"
              className="dialog-close"
              aria-label="Close menu"
              autoFocus
              onClick={smoothClose}
            >
              <X size={18} />
            </button>
          </div>

          <div className="drawer-body">
            {/* 1. LIQUIDITY */}
            <section className="drawer-section" aria-labelledby="drawer-sec-liquidity">
              <div className="drawer-section-head">
                <h2 id="drawer-sec-liquidity" className="drawer-section-title">
                  <Droplets size={14} /> Liquidity
                </h2>
                <span className="badge badge-gold">Custom ERC-20</span>
              </div>
              <div className="drawer-action-grid">
                <button
                  type="button"
                  className={`drawer-tile ${activeTab === 'liquidity' && liquidityMode === 'add' ? 'active' : ''}`}
                  onClick={() => {
                    onSelectLiquidityAction('add');
                    smoothClose();
                  }}
                >
                  <Plus size={15} style={{ color: 'var(--jade)' }} />
                  <strong>Add Liquidity</strong>
                  <span>Pair &amp; deposit tokens</span>
                </button>
                <button
                  type="button"
                  className={`drawer-tile ${activeTab === 'liquidity' && liquidityMode === 'remove' ? 'active' : ''}`}
                  onClick={() => {
                    onSelectLiquidityAction('remove');
                    smoothClose();
                  }}
                >
                  <Minus size={15} style={{ color: 'var(--gold-bright)' }} />
                  <strong>Remove Liquidity</strong>
                  <span>Burn LP &amp; withdraw</span>
                </button>
                <button
                  type="button"
                  className="drawer-tile"
                  style={{ gridColumn: '1 / -1', flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between' }}
                  onClick={() => {
                    onSelectLiquidityAction('import');
                    smoothClose();
                  }}
                >
                  <span style={{ display: 'flex', alignItems: 'center', gap: 10 }}>
                    <Search size={15} style={{ color: 'var(--gold)' }} />
                    <span>
                      <strong style={{ display: 'block' }}>Import Custom Token</strong>
                      <span>Paste any 0x ERC-20 address to inspect &amp; seed pools</span>
                    </span>
                  </span>
                </button>
              </div>
            </section>

            {/* 2. CHAIN */}
            <section className="drawer-section" aria-labelledby="drawer-sec-chain">
              <div className="drawer-section-head">
                <h2 id="drawer-sec-chain" className="drawer-section-title">
                  <Layers size={14} /> Chain
                </h2>
                <span className="mono" style={{ fontSize: 11.5, color: 'var(--muted)' }}>
                  {CHAINS[chainKey]?.label} · {CHAINS[chainKey]?.chainId}
                </span>
              </div>
              <div className="drawer-chain-list" role="radiogroup" aria-label="Select network">
                {CHAIN_LIST.map((c) => {
                  const active = c.key === chainKey;
                  return (
                    <button
                      key={c.key}
                      type="button"
                      role="radio"
                      aria-checked={active}
                      className={`drawer-chain-row ${active ? 'active' : ''}`}
                      onClick={() => {
                        onSelectChain(c.key);
                      }}
                    >
                      <span style={{ display: 'flex', alignItems: 'center', gap: 10 }}>
                        <span className="chain-dot" style={{ background: c.color }} />
                        <strong style={{ fontSize: 13.5 }}>{c.label}</strong>
                        <span className="mono" style={{ fontSize: 11, color: 'var(--muted)' }}>
                          {c.native}
                        </span>
                      </span>
                      <span style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
                        <span className="mono" style={{ fontSize: 11, color: 'var(--muted)' }}>#{c.chainId}</span>
                        {active && <Check size={15} style={{ color: 'var(--gold-bright)' }} />}
                      </span>
                    </button>
                  );
                })}
              </div>
            </section>

            {/* 3. SLIPPAGE */}
            <section className="drawer-section" aria-labelledby="drawer-sec-slippage">
              <div className="drawer-section-head">
                <h2 id="drawer-sec-slippage" className="drawer-section-title">
                  <SlidersHorizontal size={14} /> Slippage
                </h2>
                <span className="mono" style={{ fontSize: 12, color: 'var(--gold-bright)', fontWeight: 700 }}>
                  {(slippageBps / 100).toFixed(2)}%
                </span>
              </div>
              <div className="segmented" role="group" aria-label="Slippage presets">
                {SLIPPAGE_PRESETS.map((s) => (
                  <button
                    key={s.bps}
                    type="button"
                    className={`seg-btn ${slippageBps === s.bps ? 'active' : ''}`}
                    onClick={() => onChangeSlippage(s.bps)}
                  >
                    {s.label}
                  </button>
                ))}
              </div>
              <div className="fee-banner" style={{ padding: '8px 12px' }}>
                <label htmlFor="drawer-custom-slip" style={{ fontSize: 12, color: 'var(--text-soft)' }}>
                  Custom (0.05–1.0%)
                </label>
                <div style={{ display: 'flex', alignItems: 'center', gap: 6 }}>
                  <input
                    id="drawer-custom-slip"
                    className="search-input mono"
                    style={{ width: 76, minHeight: 32, padding: '4px 8px', textAlign: 'right', fontSize: 13 }}
                    type="number"
                    min="0.05"
                    max="1.0"
                    step="0.05"
                    value={customSlip}
                    onChange={(e) => handleCustomSlipChange(e.target.value)}
                  />
                  <span style={{ fontSize: 12, color: 'var(--muted)' }}>%</span>
                </div>
              </div>
              <div style={{ fontSize: 11.5, color: 'var(--muted)', lineHeight: 1.5 }}>
                Applies globally to Liquidity deposits, withdrawals, and Swaps. Capped at 1.0% to protect against thin-pool sandwiching.
              </div>
            </section>

            {/* Secondary quick navigation for other Bushido modules */}
            <section className="drawer-section" aria-label="Other modules" style={{ borderTop: '1px solid var(--border)', paddingTop: 16 }}>
              <div className="card-kicker">Other Modules</div>
              <div className="chip-row">
                {EXTRA_VIEWS.map((v) => {
                  const Icon = v.icon;
                  return (
                    <button
                      key={v.id}
                      type="button"
                      className={`chip ${activeTab === v.id ? 'active' : ''}`}
                      onClick={() => {
                        onSelectTab(v.id);
                        smoothClose();
                      }}
                    >
                      <Icon size={13} /> {v.label}
                    </button>
                  );
                })}
              </div>
            </section>
          </div>
        </nav>
      </div>
    </dialog>
  );
}
