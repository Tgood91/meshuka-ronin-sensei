import React, { useState } from 'react';
import { Search, BarChart3, Sparkles, ChevronDown } from 'lucide-react';
import { fetchJson } from '../lib/api.js';

const SUGGESTIONS = [
  'Top DEXes on Base',
  'Top pools on Monad',
  'Compare chains by TVL',
  'Top Merkl APR on Base',
  'Top Aerodrome pools on Base',
  'Trending tokens on Monad',
];

export default function IntelView() {
  const [query, setQuery] = useState('Top DEXes on Base');
  const [state, setState] = useState({ loading: false, error: '', messages: [], lastQuery: '' });

  async function ask(q) {
    const clean = String(q || query).trim();
    if (!clean) return;
    setQuery(clean);
    setState({ loading: true, error: '', messages: [], lastQuery: clean });
    try {
      const j = await fetchJson('/api/intel/ask', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ query: clean }),
      });
      setState({ loading: false, error: '', messages: j.messages || [], lastQuery: clean });
    } catch (e) {
      setState({ loading: false, error: String(e?.message || e), messages: [], lastQuery: clean });
    }
  }

  const thoughts = [];
  let tableData = null;
  let chartData = null;
  let finalAnswer = '';
  let followNote = '';

  for (const m of state.messages) {
    const sm = m?.systemMessage;
    if (!sm) continue;
    if (sm.text?.textType === 'THOUGHT') thoughts.push(...(sm.text.parts || []));
    else if (sm.text?.textType === 'FINAL_RESPONSE') finalAnswer = (sm.text.parts || []).join('\n');
    else if (sm.text?.parts) followNote = sm.text.parts.join(' ');
    if (sm.data?.result) tableData = sm.data.result;
    if (sm.chart?.result?.vegaConfig) chartData = sm.chart.result.vegaConfig;
  }

  const chartValues = chartData?.data?.values || [];
  const maxChartVal = chartValues.reduce((mx, x) => Math.max(mx, Number(x.value) || 0), 1);

  return (
    <div className="stack">
      <div className="card">
        <div className="card-header">
          <div>
            <div className="card-kicker">DeFi Llama · GeckoTerminal · Merkl Live Feeds</div>
            <h2 className="card-title">
              <BarChart3 size={17} style={{ color: 'var(--gold)' }} /> DEX Intelligence Console
            </h2>
          </div>
          <span className="badge badge-jade">Zero Hallucination · Live Only</span>
        </div>

        <form
          onSubmit={(e) => {
            e.preventDefault();
            ask(query);
          }}
          style={{ display: 'flex', gap: 10, marginBottom: 14, flexWrap: 'wrap' }}
        >
          <div style={{ position: 'relative', flex: 1, minWidth: 220 }}>
            <Search
              size={16}
              style={{ position: 'absolute', left: 14, top: '50%', transform: 'translateY(-50%)', color: 'var(--muted)' }}
            />
            <input
              className="search-input"
              style={{ paddingLeft: 40 }}
              type="text"
              maxLength={300}
              placeholder="Ask about DEX volume, pools, TVL, tokens, or Merkl rewards…"
              value={query}
              onChange={(e) => setQuery(e.target.value)}
              aria-label="Ask DEX Intelligence"
            />
          </div>
          <button type="submit" className="btn-primary" style={{ width: 'auto', minHeight: 44, padding: '0 24px' }} disabled={state.loading}>
            {state.loading ? <span className="spinner" /> : <Sparkles size={15} />}
            Ask Intel
          </button>
        </form>

        <div className="chip-row">
          {SUGGESTIONS.map((s) => (
            <button key={s} type="button" className="chip" onClick={() => ask(s)}>
              {s}
            </button>
          ))}
        </div>
      </div>

      {/* Results Area */}
      <div className="card">
        {state.loading ? (
          <div style={{ display: 'flex', alignItems: 'center', gap: 10, color: 'var(--text-soft)', padding: 12 }}>
            <span className="spinner" /> Querying live open data for “{state.lastQuery}”…
          </div>
        ) : state.error ? (
          <div role="alert" className="badge badge-red" style={{ padding: '10px 14px', borderRadius: 12 }}>
            {state.error}
          </div>
        ) : !state.messages.length ? (
          <div style={{ color: 'var(--muted)', fontSize: 13.5, padding: 8 }}>
            Tap any suggestion above or ask about Base, Monad, Optimism, Arbitrum, BNB Chain, Avalanche, Ink, or Unichain liquidity and routing.
          </div>
        ) : (
          <div className="stack">
            <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 10, flexWrap: 'wrap' }}>
              <h3 className="card-title">{state.lastQuery}</h3>
              <span className="badge badge-jade">Live Open Data</span>
            </div>

            {finalAnswer && (
              <div style={{ fontSize: 14.5, lineHeight: 1.65, color: 'var(--text)' }}>
                {finalAnswer}
              </div>
            )}

            {chartValues.length > 0 && (
              <div className="token-well">
                <div className="well-top">
                  <span>{chartData?.encoding?.y?.title || 'Metric'}</span>
                  <span>{chartData?.encoding?.x?.title || ''}</span>
                </div>
                <div className="bar-chart">
                  {chartValues.map((row, idx) => {
                    const pct = Math.max(3, ((Number(row.value) || 0) / maxChartVal) * 100);
                    return (
                      <div key={`${row.name}-${idx}`} className="bar-row">
                        <span style={{ overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap', color: 'var(--text-soft)' }}>
                          {row.name}
                        </span>
                        <div className="bar-track">
                          <div className="bar-fill" style={{ width: `${pct}%` }} />
                        </div>
                        <span className="mono" style={{ fontSize: 12, color: 'var(--gold-bright)' }}>
                          {row.label || Number(row.value).toLocaleString()}
                        </span>
                      </div>
                    );
                  })}
                </div>
              </div>
            )}

            {tableData?.schema?.fields && tableData?.data?.length > 0 && (
              <div className="table-wrapper" tabIndex={0} role="region" aria-label={`Intel data for ${state.lastQuery}`}>
                <table className="data-table stackable">
                  <thead>
                    <tr>
                      {tableData.schema.fields.map((f, i) => (
                        <th key={f.name} scope="col" className={i > 0 ? 'num-col' : ''}>
                          {f.name}
                        </th>
                      ))}
                    </tr>
                  </thead>
                  <tbody>
                    {tableData.data.map((row, rIdx) => (
                      <tr key={rIdx}>
                        {tableData.schema.fields.map((f, cIdx) =>
                          cIdx === 0 ? (
                            <th key={f.name} scope="row">
                              {String(row[f.name] ?? '—')}
                            </th>
                          ) : (
                            <td key={f.name} data-label={f.name} className="num-col">
                              {String(row[f.name] ?? '—')}
                            </td>
                          ),
                        )}
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}

            {thoughts.length > 0 && (
              <details style={{ fontSize: 12.5, color: 'var(--muted)' }}>
                <summary style={{ cursor: 'pointer', display: 'inline-flex', alignItems: 'center', gap: 6 }}>
                  <ChevronDown size={14} /> Methodology &amp; Data Sources ({thoughts.length})
                </summary>
                <ul style={{ marginTop: 8, paddingLeft: 18, lineHeight: 1.7 }}>
                  {thoughts.map((t, i) => (
                    <li key={i}>{t}</li>
                  ))}
                </ul>
              </details>
            )}

            {followNote && <div style={{ fontSize: 12, color: 'var(--muted)' }}>{followNote}</div>}
          </div>
        )}
      </div>
    </div>
  );
}
