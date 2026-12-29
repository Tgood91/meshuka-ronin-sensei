import { ethers } from 'ethers';

export function shortAddr(addr) {
  if (!addr || addr.length < 10) return addr || '';
  return `${addr.slice(0, 6)}…${addr.slice(-4)}`;
}

export function fmtUnits(raw, decimals = 18, maxPlaces = 6) {
  if (raw == null || raw === '') return '—';
  try {
    const str = ethers.formatUnits(BigInt(String(raw)), decimals);
    const [whole, frac = ''] = str.split('.');
    if (!frac) return Number(whole).toLocaleString();
    const trimmed = frac.slice(0, maxPlaces).replace(/0+$/, '');
    return trimmed ? `${Number(whole).toLocaleString()}.${trimmed}` : Number(whole).toLocaleString();
  } catch {
    return '—';
  }
}

export function fmtUsd(n) {
  const v = Number(n);
  if (!Number.isFinite(v) || v === 0) return '—';
  if (Math.abs(v) >= 1e9) return `$${(v / 1e9).toFixed(2)}B`;
  if (Math.abs(v) >= 1e6) return `$${(v / 1e6).toFixed(2)}M`;
  if (Math.abs(v) >= 1e3) return `$${(v / 1e3).toFixed(1)}K`;
  if (Math.abs(v) < 0.01) return '<$0.01';
  return `$${v.toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;
}

export function parseTokenAmount(value, decimals) {
  const clean = String(value || '').trim();
  if (!clean || !/^\d*(\.\d*)?$/.test(clean) || Number(clean) <= 0) return null;
  try {
    return ethers.parseUnits(clean, decimals);
  } catch {
    return null;
  }
}

export function tokenHue(symbol = '') {
  let h = 0;
  for (let i = 0; i < symbol.length; i += 1) h = (h * 31 + symbol.charCodeAt(i)) % 360;
  return `hsl(${h} 58% 42%)`;
}

export const VIRTUE_KANJI = {
  gi: '義',
  yu: '勇',
  jin: '仁',
  rei: '礼',
  makoto: '誠',
  meiyo: '名誉',
  chugi: '忠義',
};
