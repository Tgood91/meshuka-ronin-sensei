import React, { useCallback, useEffect, useState } from 'react';
import { Gift, RefreshCw, Droplets, ExternalLink } from 'lucide-react';
import DojoPond from './DojoPond.jsx';
import { fmtUsd, shortAddr } from '../lib/format.js';
import { sendWalletTx } from '../lib/wallet.js';

const MERKL_CHAINS = [
  { id: 8453, label: 'Base', explorer: 'https://basescan.org' },
  { id: 143, label: 'Monad', explorer: 'https://monadscan.com' },
  { id: 1, label: 'Ethereum', explorer: 'https://etherscan.io' },
  { id: 10, label: 'Optimism', explorer: 'https://optimistic.etherscan.io' },
];

export default function RewardsView({ wallet, onOpenConnect }) {
  const [oppChain, setOppChain] = useState(8453);
  const [opps, setOpps] = useState({ loading: true, items: [], error: '' });
  const [rewards, setRewards] = useState({ loading: false, data: null, error: '' });
  const [faucet, setFaucet] = useState(null);
  const [claimMsg, setClaimMsg] = useState('');

  const loadOpps = useCallback(async () => {
    setOpps({ loading: true, items: [], error: '' });
    try {
      const r = await fetch(`/api/merkl/opportunities?chainId=${oppChain}&items=15`);
      const j = await r.json();
      if (!r.ok) throw new Error(j.error || `Merkl ${r.status}`);
      const list = Array.isArray(j) ? j : j.opportunities || j.items || [];
      setOpps({ loading: false, items: list, error: '' });
    } catch (e) {
      setOpps({ loading: false, items: [], error: String(e?.message || e) });
    }
  }, [oppChain]);

  const loadRewards = useCallback(async () => {
    if (!wallet.address) {
      setRewards({ loading: false, data: null, error: '' });
      return;
    }
    setRewards({ loading: true, data: null, error: '' });
    try {
      const [rw, fc] = await Promise.all([
        fetch(`/api/merkl/rewards?address=${wallet.address}`).then((r) => r.json()),
        fetch(`/api/faucet/status?address=${wallet.address}`).then((r) => r.json()).catch(() => null),
      ]);
      setRewards({ loading: false, data: rw, error: rw.error || '' });
      setFaucet(fc);
    } catch (e) {
      setRewards({ loading: false, data: null, error: String(e?.message || e) });
    }
  }, [wallet.address]);

  useEffect(() => {
    loadOpps();
  }, [loadOpps]);

  useEffect(() => {
    loadRewards();
  }, [loadRewards]);

  async function claimMerkl(chainId) {
    if (!wallet.address || wallet.isWatchOnly || !wallet.provider) {
      onOpenConnect();
      return;
    }
    setClaimMsg('Building verified Merkl Distributor calldata…');
    try {
      const r = await fetch(`/api/merkl/claim-data?address=${wallet.address}&chainId=${chainId}`);
      const j = await r.json();
      if (!r.ok || !j.claimable) throw new Error(j.reason || j.error || 'Nothing claimable right now');
      setClaimMsg('Confirm Merkl claim in your wallet…');
      const sent = await sendWalletTx(wallet.provider, { to: j.to, data: j.data, value: '0' });
      await sent.wait();
      setClaimMsg(`Claimed Merkl rewards ✓ ${sent.hash.slice(0, 12)}…`);
      loadRewards();
    } catch (e) {
      setClaimMsg(`Claim skipped: ${String(e?.shortMessage || e?.message || e).slice(0, 120)}`);
    }
  }

  async function claimFaucet() {
    if (!wallet.address) {
      onOpenConnect();
      return;
    }
    setClaimMsg('Requesting starter MON from faucet…');
    try {
      const r = await fetch('/api/faucet/claim', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ address: wallet.address }),
      });
      const j = await r.json();
      if (!r.ok) throw new Error(j.error || 'Faucet unavailable');
      setClaimMsg(`Sent ${j.amountMon} MON ✓ ${j.hash?.slice(0, 12) || ''}`);
      loadRewards();
    } catch (e) {
      setClaimMsg(`Faucet: ${String(e?.message || e).slice(0, 120)}`);
    }
  }

  return (
    <div className="workbench wide">
      {/* LEFT: Live Merkl Opportunities Table */}
      <div className="card">
        <div className="card-header">
          <div>
            <div className="card-kicker">Merkl V4 · Live Incentives</div>
            <h2 className="card-title">
              <Gift size={17} style={{ color: 'var(--gold)' }} /> Yield Opportunities
            </h2>
          </div>
          <button type="button" className="btn-secondary" style={{ minHeight: 34, padding: '0 10px' }} onClick={loadOpps}>
            <RefreshCw size={13} />
          </button>
        </div>

        <div className="chip-row" style={{ marginBottom: 14 }}>
          {MERKL_CHAINS.map((c) => (
            <button
              key={c.id}
              type="button"
              className={`chip ${oppChain === c.id ? 'active' : ''}`}
              onClick={() => setOppChain(c.id)}
            >
              {c.label}
            </button>
          ))}
        </div>

        {opps.error && (
          <div role="alert" className="badge badge-red" style={{ padding: '8px 12px', borderRadius: 10, marginBottom: 12 }}>
            {opps.error}
          </div>
        )}

        <div className="table-wrapper" tabIndex={0} role="region" aria-label="Merkl live opportunities">
          <table className="data-table stackable">
            <thead>
              <tr>
                <th scope="col">Opportunity</th>
                <th scope="col" className="num-col">APR</th>
                <th scope="col" className="num-col">TVL</th>
                <th scope="col" className="num-col">Daily</th>
              </tr>
            </thead>
            <tbody>
              {opps.loading ? (
                <tr>
                  <td colSpan={4} style={{ textAlign: 'center', color: 'var(--muted)', padding: 24 }}>
                    Loading live Merkl V4 campaigns…
                  </td>
                </tr>
              ) : opps.items.length === 0 ? (
                <tr>
                  <td colSpan={4} style={{ textAlign: 'center', color: 'var(--muted)', padding: 24 }}>
                    No active Merkl campaigns returned for this chain.
                  </td>
                </tr>
              ) : (
                opps.items.map((o, idx) => (
                  <tr key={o.id || idx}>
                    <th scope="row">
                      <div style={{ fontWeight: 700, color: 'var(--text)' }}>{o.name || o.identifier || 'Campaign'}</div>
                      <div style={{ fontSize: 11, color: 'var(--muted)', fontWeight: 400 }}>
                        {o.protocol?.name || o.action || 'Liquidity'}
                      </div>
                    </th>
                    <td data-label="APR" className="num-col">
                      <span className="badge badge-jade mono">
                        {Number.isFinite(Number(o.apr)) ? `${Number(o.apr).toFixed(1)}%` : '—'}
                      </span>
                    </td>
                    <td data-label="TVL" className="num-col">
                      {fmtUsd(o.tvl)}
                    </td>
                    <td data-label="Daily" className="num-col">
                      {fmtUsd(o.dailyRewards)}
                    </td>
                  </tr>
                ))
              )}
            </tbody>
          </table>
        </div>
      </div>

      {/* RIGHT: Wallet Rewards & Monad Faucet Pond */}
      <div className="stack">
        <div className="card">
          <div className="card-header">
            <div>
              <div className="card-kicker">Distributor · 0x3Ef3…d9Ae</div>
              <h3 className="card-title">Your Claimable Rewards</h3>
            </div>
            {wallet.address && (
              <button type="button" className="btn-secondary" style={{ minHeight: 34, padding: '0 10px' }} onClick={loadRewards}>
                <RefreshCw size={13} />
              </button>
            )}
          </div>

          {!wallet.address ? (
            <div className="token-well" style={{ textAlign: 'center' }}>
              <p style={{ fontSize: 13, color: 'var(--text-soft)', margin: '0 0 12px' }}>
                Connect or watch any address to inspect claimable Merkl proofs on Ethereum, Base, and Monad.
              </p>
              <button type="button" className="btn-secondary" onClick={onOpenConnect}>
                Connect or Watch Address
              </button>
            </div>
          ) : rewards.loading ? (
            <div style={{ fontSize: 13, color: 'var(--muted)' }}>Reading Merkl proofs for {shortAddr(wallet.address)}…</div>
          ) : (
            <div className="stack" style={{ gap: 10 }}>
              {(rewards.data?.chains || []).map((c) => {
                const meta = MERKL_CHAINS.find((m) => m.id === c.chainId) || { label: `Chain ${c.chainId}` };
                const claimable = (c.rewards || []).filter((r) => r.claimReady);
                return (
                  <div key={c.chainId} className="token-well">
                    <div className="well-top">
                      <strong>{meta.label}</strong>
                      <span className="mono" style={{ color: claimable.length ? 'var(--jade)' : 'var(--muted)' }}>
                        {c.claimableUsd > 0 ? fmtUsd(c.claimableUsd) : '$0.00 claimable'}
                      </span>
                    </div>
                    {claimable.length > 0 ? (
                      <button type="button" className="btn-secondary" style={{ width: '100%' }} onClick={() => claimMerkl(c.chainId)}>
                        Claim {claimable.length} token(s) on {meta.label}
                      </button>
                    ) : (
                      <div style={{ fontSize: 12, color: 'var(--muted)' }}>
                        {c.error ? c.error : 'No unsettled proofs ready on this chain.'}
                      </div>
                    )}
                  </div>
                );
              })}
            </div>
          )}

          {claimMsg && (
            <div style={{ fontSize: 12.5, color: 'var(--gold-bright)', marginTop: 10 }} role="status">
              {claimMsg}
            </div>
          )}
        </div>

        <div className="card">
          <div className="card-header" style={{ marginBottom: 10 }}>
            <div>
              <div className="card-kicker">Starter Gas Pond</div>
              <h3 className="card-title">
                <Droplets size={16} style={{ color: 'var(--gold)' }} /> Monad Starter Faucet
              </h3>
            </div>
            <span className={`badge ${faucet?.enabled ? 'badge-jade' : 'badge-gold'}`}>
              {faucet?.enabled ? 'Active' : 'Optional Key'}
            </span>
          </div>
          <DojoPond name="Monad starter gas faucet pond" />
          <div style={{ marginTop: 12, display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 10, flexWrap: 'wrap' }}>
            <span style={{ fontSize: 12.5, color: 'var(--text-soft)' }}>
              {faucet?.enabled
                ? `Eligible wallets receive ${faucet.dripMon} MON for gas every 4 hours.`
                : 'Faucet drips activate when FAUCET_PRIVATE_KEY is configured on the server.'}
            </span>
            {faucet?.enabled && faucet?.eligible && (
              <button type="button" className="btn-secondary" onClick={claimFaucet}>
                Claim {faucet.dripMon} MON
              </button>
            )}
          </div>
          <a
            href="https://app.merkl.xyz"
            target="_blank"
            rel="noreferrer"
            style={{ display: 'inline-flex', alignItems: 'center', gap: 5, fontSize: 12, marginTop: 12 }}
          >
            Open Merkl App <ExternalLink size={12} />
          </a>
        </div>
      </div>
    </div>
  );
}
