'use client';
import {useCallback, useEffect, useRef, useState} from 'react';

type Opts = {method?: string; body?: any; text?: string; signal?: AbortSignal; why?: string};
export class ApiError extends Error { constructor(public status: number, message: string) { super(message); } }

export async function raw<T = any>(path: string, o: Opts = {}): Promise<T> {
  let r: Response;
  try {
    r = await fetch('/api' + path, {method: o.method ?? 'GET', signal: o.signal, headers: o.text != null ? {'content-type': 'text/plain'} : o.body ? {'content-type': 'application/json'} : {},
      body: o.text ?? (o.body ? JSON.stringify(o.body) : undefined)});
  } catch (e: any) {
    if (e.name === 'AbortError') throw e;
    throw new ApiError(0, 'The server can’t be reached.');
  }
  const v = await r.json().catch(() => null);
  if (!r.ok) throw new ApiError(r.status, typeof v?.detail === 'string' ? v.detail : r.status === 422 ? 'Something in the form isn’t right.' : `The server answered ${r.status}.`);
  return v;
}
// The dialog that asks for the passkey lives in the shell. It answers true once the owner has used it.
let ask: ((why: string) => Promise<boolean>) | null = null;
export const onAsk = (f: typeof ask) => { ask = f; };

export async function api<T = any>(path: string, o: Opts = {}): Promise<T> {
  try { return await raw<T>(path, o); } catch (e) {
    if (e instanceof ApiError && e.status === 401 && !location.pathname.startsWith('/signin') && !path.startsWith('/auth/')) {
      location.assign('/signin'); return new Promise(() => {});
    }
    if (e instanceof ApiError && e.status === 428 && ask) {
      if (await ask(o.why ?? 'This step needs your passkey.')) return raw<T>(path, o);
      throw new ApiError(428, 'Cancelled.');
    }
    throw e;
  }
}
export const qs = (o: Record<string, any>) => {
  const p = new URLSearchParams(Object.entries(o).filter(([, v]) => v != null && v !== '').map(([k, v]) => [k, String(v)]));
  return p.size ? `?${p}` : '';
};
/** Loads a path and keeps the last answer on screen while the next one is on its way. `null` loads nothing. */
export function useData<T = any>(path: string | null) {
  const [s, set] = useState<{data: T | null; error: string; busy: boolean; path: string | null}>({data: null, error: '', busy: !!path, path: null});
  const ctl = useRef<AbortController | null>(null);
  const load = useCallback(async () => {
    ctl.current?.abort();
    if (!path) return set({data: null, error: '', busy: false, path});
    const c = ctl.current = new AbortController();
    set(x => ({...x, busy: true}));
    try { const data = await api<T>(path, {signal: c.signal}); if (!c.signal.aborted) set({data, error: '', busy: false, path}); }
    catch (e: any) { if (e.name !== 'AbortError' && !c.signal.aborted) set(x => ({data: x.path === path ? x.data : null, error: e.message, busy: false, path})); }
  }, [path]);
  useEffect(() => { load(); return () => ctl.current?.abort(); }, [load]);
  return {...s, reload: load};
}
// What arrives while a page is open
const ears = new Set<(m: any) => void>();
let es: EventSource | null = null;
export function listen() {
  if (es) return;
  es = new EventSource('/api/live');
  es.onmessage = e => { const m = JSON.parse(e.data); ears.forEach(f => f(m)); };
  es.onerror = () => { if (es?.readyState === 2) { es = null; setTimeout(listen, 5000); } };
}
export function useLive(f: (m: any) => void) {
  const r = useRef(f);
  r.current = f;
  useEffect(() => { const g = (m: any) => r.current(m); ears.add(g); return () => { ears.delete(g); }; }, []);
}
/** What a scan on the phone hears right now. Null when none runs. `seen` is called when finished results of `kind` arrive. */
export function useScan(tool: string, kind: string, device: string | null | undefined, seen: () => void) {
  const [scan, set] = useState<any>(null), last = useRef(0), go = useRef(seen);
  go.current = seen;
  useLive(m => {
    if (device && m.device !== device) return;
    if (m.type === 'scan' && m.tool === tool) { set(m.ended ? null : m); if (m.ended) setTimeout(() => go.current(), 800); }
    if (m.type === 'records' && m.kinds?.includes(kind) && Date.now() - last.current > 2000) { last.current = Date.now(); setTimeout(() => go.current(), 300); }
  });
  useEffect(() => { if (!scan) return; const t = setTimeout(() => set(null), 10_000); return () => clearTimeout(t); }, [scan]);
  return scan;
}
export async function download(path: string, name: string, why?: string) {
  const go = () => fetch('/api' + path);
  let r = await go();
  if (r.status === 428) {
    if (!ask || !(await ask(why ?? 'Exporting needs your passkey.'))) return false;
    r = await go();
  }
  if (!r.ok) throw new ApiError(r.status, (await r.json().catch(() => null))?.detail ?? 'The download failed.');
  const n = /filename="([^"]+)"/.exec(r.headers.get('content-disposition') ?? '')?.[1] ?? name;
  const u = URL.createObjectURL(await r.blob()), a = document.createElement('a');
  a.href = u; a.download = n; a.click();
  setTimeout(() => URL.revokeObjectURL(u), 10_000);
  return true;
}
