import React, { useCallback, useEffect, useMemo, useState } from 'react';
import { Shield, Flame, Compass, TrendingUp, CheckCircle2, AlertCircle, ExternalLink, RefreshCw } from 'lucide-react';
import DojoPond from './DojoPond.jsx';
import { warriorSvg } from '../dojo/warrior-art.js';
import { DOJO, fmtMon, petMood, daysSince } from '../dojo/dojo-core.js';
import { bow, bowedToday, growthStage, liveStreak, loadBow, saveBow } from '../dojo/growth.js';
import { VIRTUE_KANJI, shortAddr } from '../lib/format.js';

function VirtueRadar({ virtues }) {
  const size = 230;
  const cx = size / 2;
  const cy = size / 2;
  const rMax = 80;
  const count = virtues.length || 7;

  const point = (idx, radius) => {
    const angle = (Math.PI * 2 * idx) / count - Math.PI / 2;
    return [cx + radius * Math.cos(angle), cy + radius * Math.sin(angle)];
  };

  const rings = [0.25, 0.5, 0.75, 1];
  const polyPoints = virtues
    .map((v, i) => point(i, rMax * Math.max(0.12, v.score ?? 0.5)).join(','))
    .join(' ');

  return (
    <svg viewBox={`0 0 ${size} ${size}`} style={{ width: '100%', maxWidth: 230, display: 'block', margin: '0 auto' }} role="img" aria-label="Seven Bushido Virtues Radar">
      {rings.map((frac) => (
        <polygon
          key={frac}
          points={Array.from({ length: count }, (_, i) => point(i, rMax * frac).join(',')).join(' ')}
          fill="none"
          stroke="rgba(216,171,110,0.18)"
          strokeWidth="1"
        />
      ))}
      {virtues.map((v, i) => {
        const [x, y] = point(i, rMax);
        const [lx, ly] = point(i, rMax + 20);
        return (
          <g key={v.id}>
            <line x1={cx} y1={cy} x2={x} y2={y} stroke="rgba(255,255,255,0.08)" strokeWidth="1" />
            <text
              x={lx}
              y={ly + 4}
              textAnchor="middle"
              fill="#f3d19c"
              fontSize="11"
              fontWeight="700"
            >
              {VIRTUE_KANJI[v.id] || v.name}
            </text>
          </g>
        );
      })}
      <polygon
        points={polyPoints}
        fill="rgba(216,171,110,0.22)"
        stroke="#d8ab6e"
        strokeWidth="2"
      />
      {virtues.map((v, i) => {
        const [px, py] = point(i, rMax * Math.max(0.12, v.score ?? 0.5));
        return <circle key={v.id} cx={px} cy={py} r="3.5" fill={v.score != null ? '#2dd496' : '#d8ab6e'} />;
      })}
    </svg>
  );
}

export default function BushidoView({ wallet, onOpenConnect }) {
  const [dashboard, setDashboard] = useState({ loading: true, data: null, error: '' });
  const [dojo, setDojo] = useState({ loading: false, data: null, error: '' });
  const [selectedStrategy, setSelectedStrategy] = useState('seykota');
  const [bowRec, setBowRec] = useState(() => (wallet.address ? loadBow(wallet.address) : null));
  const [bowMsg, setBowMsg] = useState('');
  const [honorPreview, setHonorPreview] = useState(72);

  const loadAll = useCallback(async () => {
    setDashboard((prev) => ({ ...prev, loading: true, error: '' }));
    try {
      const q = wallet.address ? `?trader=${wallet.address}` : '';
      const r = await fetch(`/api/bushido/dashboard${q}`);
      const j = await r.json();
      if (!r.ok) throw new Error(j.error || `Dashboard ${r.status}`);
      setDashboard({ loading: false, data: j, error: '' });
    } catch (e) {
      setDashboard({ loading: false, data: null, error: String(e?.message || e) });
    }

    if (wallet.address) {
      setDojo({ loading: true, data: null, error: '' });
      setBowRec(loadBow(wallet.address));
      try {
        const r = await fetch(`/api/dojo?trader=${wallet.address}`);
        const j = await r.json();
        if (!r.ok) throw new Error(j.error || `Dojo ${r.status}`);
        setDojo({ loading: false, data: j, error: '' });
        if (j.warrior?.vitality) setHonorPreview(j.warrior.vitality);
      } catch (e) {
        setDojo({ loading: false, data: null, error: String(e?.message || e) });
      }
    } else {
      setDojo({ loading: false, data: null, error: '' });
    }
  }, [wallet.address]);

  useEffect(() => {
    loadAll();
  }, [loadAll]);

  const warrior = dojo.data?.warrior;
  const days = warrior?.birth ? daysSince(warrior.birth, Math.floor(Date.now() / 1000)) : 0;
  const stage = growthStage({
    days,
    level: warrior?.level || 1,
    streak: liveStreak(bowRec),
  });

  const portraitSvg = useMemo(() => {
    const addr = wallet.address || '0xBA397fAae1D5Fe10C0356f2e585bef34577ab111';
    try {
      return warriorSvg(addr, {
        level: warrior?.level || 1,
        honor: warrior?.vitality || 72,
        reputation: warrior?.focus || 50,
        stageKanji: stage.kanji,
      });
    } catch {
      return '';
    }
  }, [wallet.address, warrior, stage.kanji]);

  const virtues = dashboard.data?.virtues || [];
  const strategies = dashboard.data?.strategies || [];
  const activeStrat = strategies.find((s) => s.id === selectedStrategy) || strategies[0];

  // VirtueFeeRouter discount curve (View 4 from UI_WIREFRAME.md): base 25 bps -> up to 60% discount at honor >= 80
  const baseFeeBps = 25;
  const maxDiscountPct = 60;
  const effectiveDiscount = honorPreview >= 50 ? Math.min(maxDiscountPct, Math.round(((honorPreview - 50) / 50) * maxDiscountPct)) : 0;
  const effectiveFeeBps = +(baseFeeBps * (1 - effectiveDiscount / 100)).toFixed(2);

  const handleBow = () => {
    if (!wallet.address) {
      onOpenConnect();
      return;
    }
    const next = bow(bowRec || undefined);
    saveBow(wallet.address, next);
    setBowRec(next);
    setBowMsg(next.streak > 1 ? `Bowed to the dojo · ${next.streak}-day streak.` : 'Bowed today. Return tomorrow to build your streak.');
  };

  return (
    <div className="workbench wide">
      {/* LEFT: Your Dojo, Pond, Kabuto Warrior & 7 Virtues */}
      <div className="stack">
        <div className="card">
          <div className="card-header">
            <div>
              <div className="card-kicker">Monad &amp; Base On-Chain Dojo</div>
              <h2 className="card-title">⛩ Your Dojo &amp; Warrior</h2>
            </div>
            <div style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
              {dojo.data && (
                <span className={`badge ${dojo.data.hasPass || dojo.data.hasBasePass ? 'badge-jade' : 'badge-gold'}`}>
                  {dojo.data.hasPass ? 'Dojo Pass ✓ (Monad)' : dojo.data.hasBasePass ? 'Dojo Pass ✓ (Base)' : 'No Dojo Pass'}
                </span>
              )}
              <button type="button" className="btn-secondary" style={{ minHeight: 34, padding: '0 10px' }} onClick={loadAll}>
                <RefreshCw size={13} />
              </button>
            </div>
          </div>

          <DojoPond
            stageIndex={stage.index}
            bowed={bowedToday(bowRec)}
            streak={liveStreak(bowRec)}
            name={`${stage.name}, ${stage.blurb}`}
          />

          <div style={{ display: 'flex', gap: 16, alignItems: 'center', marginTop: 14, flexWrap: 'wrap' }}>
            <div
              style={{
                width: 96,
                height: 96,
                borderRadius: 18,
                overflow: 'hidden',
                border: '2px solid var(--border-strong)',
                flex: 'none',
              }}
              dangerouslySetInnerHTML={{ __html: portraitSvg }}
            />
            <div style={{ flex: 1, minWidth: 200 }}>
              <div style={{ display: 'flex', alignItems: 'baseline', justifyContent: 'space-between', gap: 8 }}>
                <strong style={{ fontSize: 17 }}>
                  <span className="kanji" style={{ color: 'var(--gold)' }}>{stage.kanji}</span> {stage.name}
                </strong>
                <span className="badge badge-slate">
                  {warrior?.registered ? `Level ${warrior.level} · ${petMood(warrior.vitality)}` : wallet.address ? 'Unregistered' : 'Preview Kabuto'}
                </span>
              </div>
              <p style={{ fontSize: 12.5, color: 'var(--text-soft)', margin: '4px 0 8px' }}>{stage.blurb}</p>
              <div className="progress-track">
                <div className="progress-fill" style={{ width: `${Math.max(8, stage.pct)}%` }} />
              </div>
              <div style={{ display: 'flex', justifyContent: 'space-between', fontSize: 11.5, color: 'var(--muted)', marginTop: 6 }}>
                <span>{warrior?.registered ? `Honor ${warrior.vitality} · Focus ${warrior.focus}` : 'Deterministic Kabuto forged from wallet'}</span>
                <span>{dojo.data?.monWei ? `${fmtMon(BigInt(dojo.data.monWei))} MON` : shortAddr(wallet.address || DOJO.warrior)}</span>
              </div>
            </div>
          </div>

          <div style={{ display: 'flex', gap: 10, marginTop: 14, flexWrap: 'wrap' }}>
            <button
              type="button"
              className="btn-secondary"
              style={{ flex: 1 }}
              disabled={wallet.address && bowedToday(bowRec)}
              onClick={handleBow}
            >
              <Flame size={15} style={{ color: 'var(--vermilion)' }} />
              {wallet.address && bowedToday(bowRec)
                ? `Bowed Today · ${liveStreak(bowRec)}d Streak`
                : 'Bow to Your Dojo (Daily)'}
            </button>
            <a
              href={`https://monadscan.com/address/${DOJO.pass}`}
              target="_blank"
              rel="noreferrer"
              className="btn-secondary"
            >
              Monad Pass <ExternalLink size={13} />
            </a>
            <a
              href={`https://basescan.org/address/${DOJO.basePass.address}`}
              target="_blank"
              rel="noreferrer"
              className="btn-secondary"
            >
              Base Pass <ExternalLink size={13} />
            </a>
          </div>
          {bowMsg && <div style={{ fontSize: 12, color: 'var(--jade)', marginTop: 8 }}>{bowMsg}</div>}
        </div>

        {/* 7 Bushido Virtues */}
        <div className="card">
          <div className="card-header">
            <div>
              <div className="card-kicker">七徳 · BushidoVirtueRegistry</div>
              <h3 className="card-title">
                <Compass size={16} style={{ color: 'var(--gold)' }} /> Seven Virtue Compass
              </h3>
            </div>
            <span className="badge badge-gold">
              {dashboard.data?.source === 'on-chain' ? 'On-Chain Live' : 'Neutral Baseline'}
            </span>
          </div>

          <div style={{ display: 'grid', gridTemplateColumns: 'minmax(0, 220px) 1fr', gap: 16, alignItems: 'center' }} className="virtue-layout">
            <VirtueRadar virtues={virtues} />
            <div className="virtue-grid">
              {virtues.map((v) => (
                <div key={v.id} className="virtue-card">
                  <div className="virtue-kanji-bg">{VIRTUE_KANJI[v.id]}</div>
                  <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'baseline' }}>
                    <strong style={{ fontSize: 14 }}>{v.name}</strong>
                    <span className="mono" style={{ fontSize: 12.5, color: 'var(--gold-bright)' }}>
                      {v.score == null ? '—' : `${Math.round(v.score * 100)}%`}
                    </span>
                  </div>
                  <div style={{ fontSize: 11, color: 'var(--muted)' }}>{v.meaning} · {v.principle}</div>
                  <div className="progress-track">
                    <div className="progress-fill" style={{ width: `${(v.score ?? 0.5) * 100}%` }} />
                  </div>
                </div>
              ))}
            </div>
          </div>
        </div>
      </div>

      {/* RIGHT: Virtue-Gated Strategies & VirtueFeeRouter */}
      <div className="stack">
        <div className="card">
          <div className="card-header">
            <div>
              <div className="card-kicker">Live Signal Engine</div>
              <h2 className="card-title">
                <TrendingUp size={16} style={{ color: 'var(--jade)' }} /> Virtue-Gated Strategies
              </h2>
            </div>
            <span className="badge badge-slate">3 Playbooks</span>
          </div>

          <div className="stack" style={{ gap: 10, marginBottom: 14 }}>
            {strategies.map((s) => {
              const active = s.id === activeStrat?.id;
              return (
                <button
                  key={s.id}
                  type="button"
                  className={`list-btn ${active ? 'active' : ''}`}
                  onClick={() => setSelectedStrategy(s.id)}
                >
                  <div>
                    <strong style={{ display: 'block', fontSize: 14.5 }}>{s.name}</strong>
                    <span style={{ fontSize: 12, color: 'var(--muted)' }}>{s.theme}</span>
                  </div>
                  <span
                    className={`badge ${
                      s.status === 'active' ? 'badge-jade' : s.status === 'gated' ? 'badge-amber' : 'badge-gold'
                    }`}
                  >
                    {s.status === 'active' ? <CheckCircle2 size={12} /> : <AlertCircle size={12} />}
                    {s.status || 'live'}
                  </span>
                </button>
              );
            })}
          </div>

          {activeStrat && (
            <div className="token-well">
              <div className="well-top">
                <span>{activeStrat.name} — Live Signal</span>
                {typeof activeStrat.confidence === 'number' && activeStrat.confidence > 0 && (
                  <span className="badge badge-jade mono">{Math.round(activeStrat.confidence * 100)}% conf</span>
                )}
              </div>
              <p style={{ fontSize: 13, color: 'var(--text-soft)', margin: '0 0 10px' }}>{activeStrat.description}</p>
              <div className="mono" style={{ fontSize: 14, color: 'var(--gold-bright)', fontWeight: 600 }}>
                {activeStrat.lastSignal || 'Waiting for next signal tick…'}
              </div>
            </div>
          )}
        </div>

        {/* VirtueFeeRouter Discount Curve (View 4 from UI_WIREFRAME.md) */}
        <div className="card">
          <div className="card-header">
            <div>
              <div className="card-kicker">VirtueFeeRouter · Honor Curve</div>
              <h3 className="card-title">
                <Shield size={16} style={{ color: 'var(--gold)' }} /> Transparent Fee Discount
              </h3>
            </div>
            <span className="badge badge-gold">≤ 0.25% Base</span>
          </div>
          <p style={{ fontSize: 13, color: 'var(--text-soft)', margin: '0 0 14px' }}>
            Inspect how on-chain Honor reduces the Bushido swap integrator fee. Base fee is strictly capped at 0.25% (never hidden in spreads).
          </p>

          <label style={{ display: 'block', fontSize: 12.5, color: 'var(--muted)', marginBottom: 8 }}>
            Simulate Trader Honor Score: <strong className="mono" style={{ color: 'var(--gold-bright)' }}>{honorPreview} / 100</strong>
            <input
              type="range"
              min="0"
              max="100"
              value={honorPreview}
              onChange={(e) => setHonorPreview(Number(e.target.value))}
              style={{ width: '100%', accentColor: '#d8ab6e', marginTop: 8 }}
            />
          </label>

          <div className="kv-grid" style={{ marginTop: 10 }}>
            <span className="kv-k">Base integrator fee</span>
            <span className="kv-v mono">0.25% (25 bps)</span>
            <span className="kv-k">Honor discount unlocked</span>
            <span className="kv-v mono" style={{ color: 'var(--jade)' }}>-{effectiveDiscount}%</span>
            <span className="kv-k">Effective swap fee</span>
            <span className="kv-v mono" style={{ color: 'var(--gold-bright)' }}>
              {(effectiveFeeBps / 100).toFixed(3)}% ({effectiveFeeBps} bps)
            </span>
          </div>
        </div>
      </div>
    </div>
  );
}
