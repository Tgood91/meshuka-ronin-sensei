import React, { useEffect, useRef, useState } from 'react';
import { X, Wallet, Eye, Copy, Check, LogOut, ShieldCheck, ExternalLink } from 'lucide-react';
import { ethers } from 'ethers';
import { CHAINS } from '../dex/chains.js';
import { shortAddr } from '../lib/format.js';

const PRESET_WATCH_ADDRESS = '0xBA397fAae1D5Fe10C0356f2e585bef34577ab111';

export default function WalletDialog({
  open,
  onClose,
  wallets,
  connectedAddress,
  walletName,
  chainId,
  isWatchOnly,
  onConnectWallet,
  onWatchAddress,
  onDisconnect,
}) {
  const dialogRef = useRef(null);
  const [watchInput, setWatchInput] = useState('');
  const [error, setError] = useState('');
  const [busyId, setBusyId] = useState('');
  const [copied, setCopied] = useState(false);

  // Sync native modal dialog open/close state
  useEffect(() => {
    const el = dialogRef.current;
    if (!el) return;
    if (open && !el.open) {
      el.showModal();
    } else if (!open && el.open) {
      el.close();
    }
  }, [open]);

  // Safari fallback for closedby="any" light dismiss (Modern Web Guidance)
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

  const handleClose = () => {
    const el = dialogRef.current;
    if (el) el.returnValue = '';
    setError('');
    onClose();
  };

  async function pickWallet(w) {
    setBusyId(w.id);
    setError('');
    try {
      await onConnectWallet(w);
      onClose();
    } catch (e) {
      setError(String(e?.shortMessage || e?.message || 'Connection declined').slice(0, 140));
    } finally {
      setBusyId('');
    }
  }

  function submitWatch(e) {
    e.preventDefault();
    const raw = watchInput.trim();
    if (!ethers.isAddress(raw)) {
      setError('Enter a valid 0x EVM address to inspect read-only.');
      return;
    }
    onWatchAddress(ethers.getAddress(raw));
    setWatchInput('');
    setError('');
    onClose();
  }

  function copyAddr() {
    if (!connectedAddress) return;
    navigator.clipboard?.writeText(connectedAddress);
    setCopied(true);
    setTimeout(() => setCopied(false), 1600);
  }

  const activeChain = Object.values(CHAINS).find((c) => c.chainId === chainId);

  return (
    <dialog
      ref={dialogRef}
      className="bushido-dialog"
      {...{ closedby: 'any' }}
      aria-labelledby="wallet-dialog-title"
      onClose={handleClose}
    >
      <div className="dialog-head">
        <h1 id="wallet-dialog-title" className="dialog-title">
          {connectedAddress ? 'Wallet & Session' : 'Connect Wallet'}
        </h1>
        <button type="button" className="dialog-close" onClick={() => dialogRef.current?.close()} aria-label="Close wallet dialog">
          <X size={18} />
        </button>
      </div>

      <div className="dialog-body">
        {connectedAddress ? (
          <>
            <div className="token-well">
              <div className="well-top">
                <span>{isWatchOnly ? 'Read-Only Watch Mode' : walletName || 'Connected Wallet'}</span>
                <span className={`badge ${isWatchOnly ? 'badge-amber' : 'badge-jade'}`}>
                  {isWatchOnly ? 'Inspecting' : activeChain?.label || `Chain ${chainId}`}
                </span>
              </div>
              <div className="mono" style={{ fontSize: 14, wordBreak: 'break-all', marginBottom: 12 }}>
                {connectedAddress}
              </div>
              <div className="chip-row">
                <button type="button" className="btn-secondary" onClick={copyAddr}>
                  {copied ? <Check size={15} /> : <Copy size={15} />}
                  {copied ? 'Copied' : 'Copy Address'}
                </button>
                <a
                  className="btn-secondary"
                  href={`${activeChain?.explorer || 'https://basescan.org'}/address/${connectedAddress}`}
                  target="_blank"
                  rel="noreferrer"
                >
                  <ExternalLink size={15} /> Explorer
                </a>
              </div>
            </div>

            <button
              type="button"
              className="btn-secondary"
              style={{ width: '100%', borderColor: 'rgba(224,79,71,0.4)', color: '#fca5a5' }}
              onClick={() => {
                onDisconnect();
                dialogRef.current?.close();
              }}
            >
              <LogOut size={16} /> Disconnect Session
            </button>
          </>
        ) : (
          <>
            <div style={{ fontSize: 13, color: 'var(--text-soft)', display: 'flex', gap: 8, alignItems: 'center' }}>
              <ShieldCheck size={16} style={{ color: 'var(--jade)', flex: 'none' }} />
              <span>Non-custodial. Every swap &amp; bridge transaction is dry-run simulated before your wallet signs.</span>
            </div>

            <div className="card-kicker" style={{ marginTop: 4 }}>
              Detected Browser Wallets (EIP-6963)
            </div>

            {wallets.length > 0 ? (
              <div className="stack" style={{ gap: 8 }}>
                {wallets.map((w) => (
                  <button
                    key={w.id}
                    type="button"
                    className="list-btn"
                    disabled={busyId === w.id}
                    onClick={() => pickWallet(w)}
                    autofocus={wallets[0].id === w.id}
                  >
                    <span style={{ display: 'flex', alignItems: 'center', gap: 12 }}>
                      {w.icon ? (
                        <img src={w.icon} alt="" width={28} height={28} style={{ borderRadius: 8 }} />
                      ) : (
                        <Wallet size={22} style={{ color: 'var(--gold)' }} />
                      )}
                      <span>
                        <strong style={{ display: 'block', fontSize: 14.5 }}>{w.name}</strong>
                        <span style={{ fontSize: 11.5, color: 'var(--muted)' }}>{w.rdns || 'Injected provider'}</span>
                      </span>
                    </span>
                    <span className="badge badge-gold">{busyId === w.id ? 'Connecting…' : 'Connect'}</span>
                  </button>
                ))}
              </div>
            ) : (
              <div className="token-well" style={{ fontSize: 13, color: 'var(--text-soft)' }}>
                No browser wallet extension detected in this session. Open in MetaMask, Rabby, Zerion, or Coinbase Wallet — or use Read-Only Watch Mode below to inspect any address across Dojo, Virtues, and Merkl Rewards.
              </div>
            )}

            <div className="card-kicker" style={{ marginTop: 8 }}>
              Inspect Address (Read-Only)
            </div>
            <form onSubmit={submitWatch} className="stack" style={{ gap: 8 }}>
              <input
                className="search-input mono"
                type="text"
                placeholder="0x… paste any EVM address"
                value={watchInput}
                onChange={(e) => setWatchInput(e.target.value)}
                aria-label="Inspect EVM wallet address"
              />
              <div className="chip-row" style={{ justifyContent: 'space-between', alignItems: 'center' }}>
                <button
                  type="button"
                  className="chip"
                  onClick={() => {
                    onWatchAddress(PRESET_WATCH_ADDRESS);
                    dialogRef.current?.close();
                  }}
                >
                  <Eye size={13} /> Inspect Treasury ({shortAddr(PRESET_WATCH_ADDRESS)})
                </button>
                <button type="submit" className="btn-secondary">
                  <Eye size={15} /> Watch
                </button>
              </div>
            </form>

            {error && (
              <div role="alert" className="badge badge-red" style={{ padding: '8px 12px', borderRadius: 10 }}>
                {error}
              </div>
            )}
          </>
        )}
      </div>
    </dialog>
  );
}
