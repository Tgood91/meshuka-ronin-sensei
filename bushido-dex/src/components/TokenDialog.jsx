import React, { useEffect, useMemo, useRef, useState } from 'react';
import { X, Search, Check, Plus, ShieldAlert, ExternalLink } from 'lucide-react';
import { ethers } from 'ethers';
import { shortAddr, tokenHue } from '../lib/format.js';
import { fetchJson } from '../lib/api.js';

export default function TokenDialog({
  open,
  onClose,
  title,
  chain,
  tokens,
  selectedSymbol,
  onSelect,
  onImportCustomToken,
}) {
  const dialogRef = useRef(null);
  const inputRef = useRef(null);
  const [query, setQuery] = useState('');
  const [lookup, setLookup] = useState({ loading: false, token: null, error: '' });

  useEffect(() => {
    const el = dialogRef.current;
    if (!el) return;
    if (open && !el.open) {
      setQuery('');
      setLookup({ loading: false, token: null, error: '' });
      el.showModal();
      setTimeout(() => inputRef.current?.focus(), 20);
    } else if (!open && el.open) {
      el.close();
    }
  }, [open]);

  // Safari fallback for closedby="any" light dismiss
  useEffect(() => {
    const el = dialogRef.current;
    if (!el || 'closedBy' in HTMLDialogElement.prototype) return;
    const isOutside = (e) => {
      const r = el.getBoundingClientRect();
      return e.clientX < r.left || e.clientX > r.right || e.clientY < r.top || e.clientY > r.bottom;
    };
    let pressedOutside = false;
    const onDown = (e) => {
      pressedOutside = isOutside(e);
    };
    const onUp = (e) => {
      if (pressedOutside && isOutside(e)) el.close();
    };
    el.addEventListener('pointerdown', onDown);
    el.addEventListener('pointerup', onUp);
    return () => {
      el.removeEventListener('pointerdown', onDown);
      el.removeEventListener('pointerup', onUp);
    };
  }, []);

  const filtered = useMemo(() => {
    const q = query.trim().toLowerCase();
    if (!q) return tokens;
    return tokens.filter(
      (t) =>
        t.symbol.toLowerCase().includes(q) ||
        t.address.toLowerCase().includes(q) ||
        (t.name && t.name.toLowerCase().includes(q)),
    );
  }, [tokens, query]);

  // Auto-resolve pasted custom 0x ERC-20 address on-chain when not already in list
  useEffect(() => {
    const raw = query.trim();
    if (!open || !chain || !ethers.isAddress(raw)) {
      setLookup({ loading: false, token: null, error: '' });
      return;
    }
    const already = tokens.find((t) => t.address.toLowerCase() === raw.toLowerCase());
    if (already) {
      setLookup({ loading: false, token: null, error: '' });
      return;
    }
    let cancelled = false;
    setLookup({ loading: true, token: null, error: '' });
    fetchJson(`/api/liquidity/token?chainKey=${encodeURIComponent(chain.key)}&address=${encodeURIComponent(raw)}`)
      .then((tok) => {
        if (!cancelled) setLookup({ loading: false, token: tok, error: '' });
      })
      .catch((e) => {
        if (!cancelled) setLookup({ loading: false, token: null, error: String(e?.message || e) });
      });
    return () => {
      cancelled = true;
    };
  }, [query, open, chain, tokens]);

  const popular = useMemo(() => tokens.slice(0, 6), [tokens]);

  return (
    <dialog
      ref={dialogRef}
      className="bushido-dialog"
      {...{ closedby: 'any' }}
      aria-labelledby="token-dialog-title"
      onClose={() => {
        if (dialogRef.current) dialogRef.current.returnValue = '';
        onClose();
      }}
    >
      <div className="dialog-head">
        <div>
          <h1 id="token-dialog-title" className="dialog-title">
            {title || 'Select Token'}
          </h1>
          {chain && (
            <div style={{ fontSize: 12, color: 'var(--muted)', display: 'flex', alignItems: 'center', gap: 6, marginTop: 2 }}>
              <span className="chain-dot" style={{ background: chain.color }} />
              {chain.label} · {tokens.length} tokens · Paste any 0x address to import
            </div>
          )}
        </div>
        <button type="button" className="dialog-close" onClick={() => dialogRef.current?.close()} aria-label="Close token picker">
          <X size={18} />
        </button>
      </div>

      <div className="dialog-body">
        <div style={{ position: 'relative' }}>
          <Search
            size={16}
            style={{ position: 'absolute', left: 13, top: '50%', transform: 'translateY(-50%)', color: 'var(--muted)' }}
          />
          {/* type="text" ensures a single Escape key press dismisses the modal cleanly */}
          <input
            ref={inputRef}
            className="search-input"
            style={{ paddingLeft: 38, paddingRight: query ? 36 : 13 }}
            type="text"
            placeholder="Search symbol or paste custom 0x address…"
            value={query}
            onChange={(e) => setQuery(e.target.value)}
            aria-label="Filter tokens or paste custom 0x contract address"
          />
          {query && (
            <button
              type="button"
              onClick={() => setQuery('')}
              aria-label="Clear search"
              style={{
                position: 'absolute',
                right: 8,
                top: '50%',
                transform: 'translateY(-50%)',
                background: 'none',
                border: 'none',
                color: 'var(--muted)',
                padding: 4,
              }}
            >
              <X size={14} />
            </button>
          )}
        </div>

        {/* Live Custom Token Resolution Card */}
        {lookup.loading && (
          <div className="token-well" style={{ display: 'flex', alignItems: 'center', gap: 10, fontSize: 13 }}>
            <span className="spinner" /> Reading ERC-20 contract on {chain?.label}…
          </div>
        )}
        {lookup.error && (
          <div role="alert" className="badge badge-red" style={{ padding: '9px 12px', borderRadius: 11 }}>
            {lookup.error}
          </div>
        )}
        {lookup.token && (
          <div className="token-well">
            <div className="well-top">
              <span style={{ display: 'inline-flex', alignItems: 'center', gap: 6, color: 'var(--gold-bright)' }}>
                <ShieldAlert size={14} /> Custom Token Detected
              </span>
              <a href={lookup.token.explorerUrl} target="_blank" rel="noreferrer" style={{ display: 'inline-flex', alignItems: 'center', gap: 4 }}>
                Contract <ExternalLink size={11} />
              </a>
            </div>
            <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 12 }}>
              <div>
                <strong style={{ fontSize: 15 }}>{lookup.token.symbol}</strong>
                <div style={{ fontSize: 12, color: 'var(--muted)' }}>
                  {lookup.token.name} · {lookup.token.decimals} dec · <span className="mono">{shortAddr(lookup.token.address)}</span>
                </div>
              </div>
              <button
                type="button"
                className="btn-secondary"
                onClick={() => {
                  onImportCustomToken?.(lookup.token);
                  onSelect(lookup.token.symbol);
                  dialogRef.current?.close();
                }}
              >
                <Plus size={14} /> Import
              </button>
            </div>
          </div>
        )}

        {!query && popular.length > 0 && (
          <div className="chip-row">
            {popular.map((t) => (
              <button
                key={`${t.symbol}-${t.address}`}
                type="button"
                className={`chip ${t.symbol === selectedSymbol ? 'active' : ''}`}
                onClick={() => {
                  onSelect(t.symbol);
                  dialogRef.current?.close();
                }}
              >
                <span className="token-avatar" style={{ width: 18, height: 18, fontSize: 9, background: tokenHue(t.symbol) }}>
                  {t.symbol.slice(0, 2)}
                </span>
                {t.symbol}
              </button>
            ))}
          </div>
        )}

        <div className="stack" style={{ gap: 6, maxHeight: 330, overflowY: 'auto' }}>
          {filtered.length === 0 && !lookup.loading && !lookup.token ? (
            <div style={{ textAlign: 'center', padding: 24, color: 'var(--muted)', fontSize: 13 }}>
              No matching tokens on {chain?.label}. Paste any 0x contract address to import a custom ERC-20.
            </div>
          ) : (
            filtered.map((t) => {
              const active = t.symbol === selectedSymbol;
              return (
                <button
                  key={`${t.symbol}-${t.address}`}
                  type="button"
                  className={`list-btn ${active ? 'active' : ''}`}
                  onClick={() => {
                    onSelect(t.symbol);
                    dialogRef.current?.close();
                  }}
                >
                  <span style={{ display: 'flex', alignItems: 'center', gap: 11, minWidth: 0 }}>
                    <span className="token-avatar" style={{ background: tokenHue(t.symbol) }}>
                      {t.symbol.slice(0, 2).toUpperCase()}
                    </span>
                    <span style={{ minWidth: 0 }}>
                      <strong style={{ display: 'flex', alignItems: 'center', gap: 6, fontSize: 14 }}>
                        {t.symbol}
                        {t.isNative && <span className="badge badge-gold">Native</span>}
                        {t.isCustom && <span className="badge badge-amber">Custom</span>}
                      </strong>
                      <span className="mono" style={{ fontSize: 11.5, color: 'var(--muted)' }}>
                        {shortAddr(t.address)} · {t.decimals} dec
                      </span>
                    </span>
                  </span>
                  {active && <Check size={16} style={{ color: 'var(--gold-bright)' }} />}
                </button>
              );
            })
          )}
        </div>
      </div>
    </dialog>
  );
}
