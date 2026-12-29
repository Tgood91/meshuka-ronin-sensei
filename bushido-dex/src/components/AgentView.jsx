import React, { useEffect, useRef, useState } from 'react';
import { Bot, Terminal, ArrowUpRight, Sparkles, ExternalLink } from 'lucide-react';
import { ethers } from 'ethers';
import { CHAINS } from '../dex/chains.js';
import {
  buildAuthorization,
  checkRequirements,
  describeResult,
  describeStatus,
  greeting,
  paymentHeader,
  typedData,
} from '../lib/agent-core.js';

const PRESET_COMMANDS = [
  'swap 100 USDC to ETH',
  'put $50 into AERO',
  'sell 0.05 ETH',
  'signal $100',
  'regime',
  'coins',
  'help',
];

function parseTradeCommand(raw) {
  const s = raw.trim();
  const low = s.toLowerCase();
  if (low === 'help') return { kind: 'help' };
  if (low === 'coins') return { kind: 'coins' };
  if (low === 'regime') return { kind: 'regime' };
  if (low === 'open') return { kind: 'open' };

  const swapMatch = s.match(/^swap\s+([\d.]+)\s+([a-zA-Z0-9.$]+)\s+(?:to|into|for)\s+([a-zA-Z0-9.$]+)$/i);
  if (swapMatch) {
    return { kind: 'plan', amount: swapMatch[1], from: swapMatch[2].toUpperCase(), to: swapMatch[3].toUpperCase() };
  }
  const putMatch = s.match(/^put\s+\$?([\d.]+)\s+(?:into|in|to)\s+([a-zA-Z0-9.$]+)$/i);
  if (putMatch) {
    return { kind: 'plan', amount: putMatch[1], from: 'USDC', to: putMatch[2].toUpperCase() };
  }
  const sellMatch = s.match(/^sell\s+([\d.]+)\s+([a-zA-Z0-9.$]+)$/i);
  if (sellMatch) {
    return { kind: 'plan', amount: sellMatch[1], from: sellMatch[2].toUpperCase(), to: 'USDC' };
  }
  const sigMatch = s.match(/^signal\s+\$?([\d.]+)$/i);
  if (sigMatch) {
    return { kind: 'plan', amount: sigMatch[1], from: 'USDC', to: 'ETH' };
  }
  return { kind: 'unknown', raw: s };
}

export default function AgentView({ wallet, macro, onOpenInSwap, onOpenConnect }) {
  const [info, setInfo] = useState(null);
  const [lines, setLines] = useState([]);
  const [cmd, setCmd] = useState('');
  const [plan, setPlan] = useState(null);
  const [busy, setBusy] = useState(false);
  const termRef = useRef(null);

  const push = (text, tone = '') =>
    setLines((prev) => [...prev, { id: `${Date.now()}-${Math.random()}`, text, tone }]);

  useEffect(() => {
    fetch('/api/agent/job')
      .then((r) => r.json())
      .then((j) => {
        setInfo(j);
        setLines([
          { id: 'greet', text: greeting(j), tone: 'dim' },
          { id: 'hint', text: 'Type a command like "swap 100 USDC to AERO", "regime", or "coins".', tone: 'dim' },
        ]);
      })
      .catch(() => {
        setLines([{ id: 'err', text: 'Could not reach Bushido-Trades agent endpoint.', tone: 'err' }]);
      });
  }, []);

  useEffect(() => {
    if (termRef.current) termRef.current.scrollTop = termRef.current.scrollHeight;
  }, [lines]);

  const status = describeStatus(info);

  function runCommand(input) {
    const clean = String(input ?? cmd).trim();
    if (!clean) return;
    setCmd('');
    push(`> ${clean}`, 'in');

    const parsed = parseTradeCommand(clean);
    if (parsed.kind === 'help') {
      push('Commands: swap <amt> <FROM> to <TO> | put $<amt> into <TOKEN> | sell <amt> <TOKEN> | regime | coins | open', 'dim');
      return;
    }
    if (parsed.kind === 'coins') {
      const syms = CHAINS.base.tokens.slice(0, 32).map((t) => t.symbol).join(', ');
      push(`Base verified coins (${CHAINS.base.tokens.length} total): ${syms}…`, 'ok');
      return;
    }
    if (parsed.kind === 'regime') {
      if (!macro) {
        push('Market regime is still loading from Coinbase Exchange…', 'warn');
      } else {
        const factors = (macro.factors || [])
          .filter((f) => f.available)
          .map((f) => `${f.symbol}: $${Number(f.last).toLocaleString(undefined, { maximumFractionDigits: 4 })} (${f.vote > 0 ? '+1 above' : '-1 below'} EMA26)`)
          .join('\n  ');
        push(`Regime: ${macro.regime} (score ${macro.regimeScore}, ${macro.marketsAvailable}/${macro.marketsTotal} markets)\n  ${factors}`, 'ok');
      }
      return;
    }
    if (parsed.kind === 'open') {
      if (!plan) {
        push('No active trade plan yet. Enter a swap command first.', 'warn');
        return;
      }
      onOpenInSwap({ chainKey: 'base', from: plan.from, to: plan.to, amount: plan.amount });
      push(`Sent ${plan.amount} ${plan.from} → ${plan.to} (Base) to the Swap tab.`, 'ok');
      return;
    }
    if (parsed.kind === 'plan') {
      const tokFrom = CHAINS.base.tokens.find((t) => t.symbol.toUpperCase() === parsed.from);
      const tokTo = CHAINS.base.tokens.find((t) => t.symbol.toUpperCase() === parsed.to);
      if (!tokFrom || !tokTo) {
        push(`Token not in Base verified list (${parsed.from} → ${parsed.to}). Type "coins" to inspect.`, 'err');
        return;
      }
      const nextPlan = { from: tokFrom.symbol, to: tokTo.symbol, amount: parsed.amount, fromAddr: tokFrom.address, toAddr: tokTo.address };
      setPlan(nextPlan);
      push(
        `Plan ready on Base: ${nextPlan.amount} ${nextPlan.from} → ${nextPlan.to}.\n` +
          `  • Market regime: ${macro?.regime || 'checking…'} (${macro?.marketsAvailable ?? '?'}/5 Coinbase feeds)\n` +
          `  • Click "Hire Agent (0.01 USDC)" to run the paid x402 multi-source audit, or "Open in Swap" to quote free right now.`,
        'ok',
      );
      return;
    }
    push(`Unrecognized command "${clean}". Type "help" for examples.`, 'warn');
  }

  async function hireAgent() {
    if (!plan) return;
    if (!wallet.address || wallet.isWatchOnly || !wallet.provider) {
      onOpenConnect();
      return;
    }
    const req = info?.accepts?.[0];
    const reqErr = checkRequirements(req);
    if (reqErr) {
      push(reqErr, 'err');
      return;
    }
    setBusy(true);
    try {
      push('Preparing EIP-3009 USDC authorization (0.01 USDC, gasless signature)…', 'dim');
      const now = Math.floor(Date.now() / 1000);
      const nonceBytes = crypto.getRandomValues(new Uint8Array(32));
      const nonce = '0x' + Array.from(nonceBytes, (b) => b.toString(16).padStart(2, '0')).join('');
      const auth = buildAuthorization({ from: wallet.address, req, now, nonce });
      const td = typedData(req, auth);
      const provider = new ethers.BrowserProvider(wallet.provider);
      const signer = await provider.getSigner();
      const sig = await signer.signTypedData(td.domain, td.types, td.message);
      const header = paymentHeader(req, auth, sig);

      push('Signature accepted. Running Bushido-Trades job on Base…', 'dim');
      const r = await fetch('/api/agent/job', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', 'X-PAYMENT': header },
        body: JSON.stringify({
          sellSymbol: plan.from,
          buySymbol: plan.to,
          sellAmount: plan.amount,
          trader: wallet.address,
        }),
      });
      const j = await r.json();
      if (!r.ok) throw new Error(j.error || `Job failed (${r.status})`);
      const res = describeResult(j);
      push(`Verdict: ${res.verdict} | Regime: ${res.regime} | Seykota: ${res.seykota}`, 'ok');
      if (res.quote) {
        push(`Best quote (${res.quote.source}): ${res.quote.sell} → ${res.quote.buy}`, 'ok');
      }
    } catch (e) {
      push(`Agent hire stopped (nothing charged): ${String(e?.shortMessage || e?.message || e).slice(0, 140)}`, 'err');
    } finally {
      setBusy(false);
    }
  }

  return (
    <div className="workbench wide">
      {/* LEFT: Neo-Terminal */}
      <div className="card">
        <div className="card-header">
          <div>
            <div className="card-kicker">ERC-8004 Agent #1219431 · Base</div>
            <h2 className="card-title">
              <Terminal size={17} style={{ color: 'var(--gold)' }} /> Bushido-Trades Terminal
            </h2>
          </div>
          <span
            className={`badge ${
              status.tone === 'success' ? 'badge-jade' : status.tone === 'error' ? 'badge-red' : 'badge-amber'
            }`}
          >
            {status.chip}
          </span>
        </div>

        <div ref={termRef} className="terminal-box" role="log" aria-live="polite" style={{ marginBottom: 12 }}>
          {lines.map((l) => (
            <div key={l.id} className={`term-line ${l.tone ? `term-${l.tone}` : ''}`}>
              {l.text}
            </div>
          ))}
        </div>

        <form
          className="terminal-input-bar"
          onSubmit={(e) => {
            e.preventDefault();
            runCommand();
          }}
          style={{ marginBottom: 12 }}
        >
          <span className="mono" style={{ color: 'var(--gold)', fontWeight: 700 }}>&gt;</span>
          <input
            type="text"
            placeholder="swap 100 USDC to AERO"
            value={cmd}
            onChange={(e) => setCmd(e.target.value)}
            aria-label="Command for Bushido-Trades agent"
          />
          <button type="submit" className="btn-secondary" style={{ minHeight: 36, padding: '0 14px' }}>
            Run
          </button>
        </form>

        <div className="chip-row" style={{ marginBottom: 14 }}>
          {PRESET_COMMANDS.map((c) => (
            <button key={c} type="button" className="chip mono" style={{ fontSize: 11.5 }} onClick={() => runCommand(c)}>
              {c}
            </button>
          ))}
        </div>

        <div style={{ display: 'flex', gap: 10, flexWrap: 'wrap' }}>
          <button
            type="button"
            className="btn-primary"
            style={{ flex: 1 }}
            disabled={!plan || busy || !status.canHire}
            onClick={hireAgent}
          >
            {busy ? <span className="spinner" /> : <Sparkles size={15} />}
            {plan ? `Hire Agent (${status.price || '0.01'} USDC · x402)` : 'Enter a swap command first'}
          </button>
          <button
            type="button"
            className="btn-secondary"
            disabled={!plan}
            onClick={() => plan && onOpenInSwap({ chainKey: 'base', from: plan.from, to: plan.to, amount: plan.amount })}
          >
            Open in Swap <ArrowUpRight size={15} />
          </button>
        </div>
      </div>

      {/* RIGHT: Agent Card & Protocol Info */}
      <div className="stack">
        <div className="card">
          <div className="card-header">
            <h3 className="card-title">
              <Bot size={17} style={{ color: 'var(--gold)' }} /> Agent Identity &amp; Endpoints
            </h3>
            <span className="badge badge-slate">x402 · A2A · MCP</span>
          </div>
          <p style={{ fontSize: 13, color: 'var(--text-soft)', margin: '0 0 14px' }}>
            Bushido-Trades quotes Base pairs across multiple aggregators, checks the 5-market Coinbase regime, and warns when a trade fights its EMA trend. Payments use gasless EIP-3009 USDC authorizations collected only on successful completion.
          </p>
          <div className="kv-grid" style={{ marginBottom: 14 }}>
            <span className="kv-k">ERC-8004 Registry ID</span>
            <span className="kv-v mono">#1219431 (Base)</span>
            <span className="kv-k">Job Fee</span>
            <span className="kv-v mono">0.01 USDC (gasless sig)</span>
            <span className="kv-k">Execution Guard</span>
            <span className="kv-v">Quotes only · routes via Swap dry-run</span>
          </div>
          <div className="chip-row">
            <a href="https://www.8004scan.io/agents/base/1219431" target="_blank" rel="noreferrer" className="btn-secondary">
              8004scan Profile <ExternalLink size={13} />
            </a>
            <a href="/.well-known/agent-card.json" target="_blank" rel="noreferrer" className="btn-secondary">
              A2A Card JSON <ExternalLink size={13} />
            </a>
          </div>
        </div>

        <div className="card">
          <div className="card-header" style={{ marginBottom: 10 }}>
            <h3 className="card-title" style={{ fontSize: 14.5 }}>
              Live 5-Market Macro Context
            </h3>
            <span className={`badge ${macro?.regime === 'RISK-ON' ? 'badge-jade' : macro?.regime === 'RISK-OFF' ? 'badge-red' : 'badge-gold'}`}>
              {macro?.regime || 'LOADING'}
            </span>
          </div>
          <div className="stack" style={{ gap: 8 }}>
            {(macro?.factors || []).map((f) => (
              <div key={f.id} style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', fontSize: 13 }}>
                <span style={{ color: 'var(--text-soft)' }}>{f.label}</span>
                {f.available ? (
                  <span className="mono" style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
                    <span>${Number(f.last).toLocaleString(undefined, { maximumFractionDigits: 4 })}</span>
                    <span className={`badge ${f.vote > 0 ? 'badge-jade' : 'badge-red'}`}>
                      {f.vote > 0 ? '+1' : '-1'}
                    </span>
                  </span>
                ) : (
                  <span className="mono" style={{ color: 'var(--muted)' }}>—</span>
                )}
              </div>
            ))}
          </div>
        </div>
      </div>
    </div>
  );
}
