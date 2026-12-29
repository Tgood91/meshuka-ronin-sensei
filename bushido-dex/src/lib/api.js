/**
 * Safe JSON fetch wrapper that handles non-JSON HTTP errors cleanly without throwing raw JSON SyntaxErrors.
 */
export async function fetchJson(url, options = {}) {
  const res = await fetch(url, options);
  const text = await res.text();
  let data = null;
  if (text) {
    try {
      data = JSON.parse(text);
    } catch {
      if (!res.ok) {
        throw new Error(`Request failed (${res.status}): ${text.slice(0, 120)}`);
      }
      throw new Error('Server returned an unexpected non-JSON response');
    }
  }
  if (!res.ok) {
    throw new Error(data?.error || data?.message || `Request failed (${res.status})`);
  }
  return data;
}
