'use client';
import {createContext, useCallback, useContext, useEffect, useRef, useState} from 'react';
import {usePathname, useRouter, useSearchParams} from 'next/navigation';
import Link from 'next/link';
import {api, listen, onAsk, useData, useLive} from '@/lib/api';
import {apps} from '@/lib/format';
import {byPhone, prove, unlockWith, why as reason} from '@/lib/passkey';
import {attempt, Dialog, go, Icon, snack} from './ui';

const NAV: ([string, string, string] | null)[] = [
  ['overview', 'Overview', 'house'], ['live', 'Live', 'activity'], ['findings', 'Findings', 'list-checks'], ['collections', 'Collections', 'folder'], ['analysis', 'Analysis', 'bot'], null,
  ['history', 'History', 'history'], ['traffic', 'Traffic', 'arrow-left-right'], ['apps', 'Apps', 'package'], ['timeline', 'Timeline', 'calendar'], null,
  ['wifi', 'Wi-Fi', 'wifi'], ['bluetooth', 'Bluetooth', 'bluetooth'], ['towers', 'Towers', 'radio-tower'], ['satellites', 'Satellites', 'satellite'], ['radio', 'Radio', 'audio-lines'], ['nfc', 'NFC', 'nfc'], null,
  ['cleaning', 'Cleaning', 'eraser'], ['devices', 'Devices', 'smartphone'], ['access', 'Access', 'key-round']];

type Ctx = {device: string; setDevice: (d: string) => void; devices: any[]; name: (id: string) => string; unlocked: number; unlock: () => Promise<boolean>; lock: () => void; reloadDevices: () => void};
const C = createContext<Ctx>(null as any);
export const useShell = () => useContext(C);
/** The item a link points at, such as /towers?ref=... */
export const useRef_ = () => useSearchParams().get('ref');

export function Shell({children}) {
  const path = usePathname().split('/')[1], router = useRouter(), devs = useData<any[]>('/devices'), finds = useData<any[]>('/findings?state=suggested'), names = useData<Record<string, string>>('/apps/names');
  const [device, setD] = useState(''), [menu, setMenu] = useState(false), [asking, setAsking] = useState<{why: string; open: boolean; done: (ok: boolean) => void} | null>(null), [unlocked, setUnlocked] = useState(0), [domain, setDomain] = useState('');
  useEffect(() => { listen(); onAsk(why => new Promise(done => setAsking({why, open: false, done}))); try { setD(localStorage.getItem('bc-device') ?? ''); } catch {}
    api('/auth/state').then(s => { if (s.unlocked) setUnlocked(Date.now() + 15 * 6e4); if (s.route === 'lan') setDomain(s.domain); }).catch(() => {}); }, []);
  useEffect(() => { if (!unlocked) return; const t = setTimeout(() => setUnlocked(0), unlocked - Date.now()); return () => clearTimeout(t); }, [unlocked]);
  if (names.data) apps.names = names.data;
  useEffect(() => setMenu(false), [path]);
  useLive(m => { if (m.type === 'records' && m.records.some((r: any) => r.kind === 'app')) names.reload(); if (['pairing', 'device'].includes(m.type)) devs.reload(); if (m.type === 'run') finds.reload(); if (m.type === 'pairing') snack('A device wants to pair. Confirm it under Devices.'); });
  const setDevice = useCallback((d: string) => { setD(d); try { localStorage.setItem('bc-device', d); } catch {} }, []);
  const list = devs.data ?? [], known = !device || list.some(d => d.id === device) ? device : '';
  const unlock = () => new Promise<boolean>(done => setAsking({why: 'Decrypted contents open for 15 minutes, then lock again.', open: true, done: ok => { if (ok) setUnlocked(Date.now() + 15 * 6e4); done(ok); }}));
  const lock = () => { attempt(() => api('/auth/lock', {method: 'POST'}), 'Locked.'); setUnlocked(0); };
  const theme = () => { const r = document.documentElement; r.dataset.mode = r.dataset.mode === 'dark' ? 'light' : 'dark'; try { localStorage.setItem('bc-theme', r.dataset.mode); } catch {} dispatchEvent(new Event('bc-theme')); };
  return <C.Provider value={{device: known, setDevice, devices: list, name: id => list.find(d => d.id === id)?.name ?? (id === 'web' ? 'Web interface' : id), unlocked, unlock, lock, reloadDevices: devs.reload}}>
    <div id="app">
      <header className="top"><Link className="brand" href="/overview">Backchatter<small>{process.env.NEXT_PUBLIC_VERSION}</small></Link><Find /><span className="sp" />
        {unlocked > 0 && <button className="pill" onClick={lock}><Icon n="lock-open" c="c-read" /><span>Contents open</span></button>}
        <select className="fd" id="dev" aria-label="Show data from" value={known} onChange={e => setDevice(e.target.value)}><option value="">All devices</option>{list.filter(d => d.state === 'active').map(d => <option key={d.id} value={d.id}>{d.name}</option>)}</select>
        <button className="ib" aria-label="Light or dark" onClick={theme}><Icon n="sun-moon" /></button>
        <button className="ib" aria-label="Sign out" onClick={async () => { await attempt(() => api('/auth/logout', {method: 'POST'})); router.push('/signin'); }}><Icon n="log-out" /></button>
        <button className="ib menu" aria-label="Menu" aria-expanded={menu} onClick={() => setMenu(!menu)}><Icon n="menu" /></button></header>
      <nav className={`side ${menu ? 'open' : ''}`} aria-label="Sections">{NAV.map((n, i) => n ? <Link key={n[0]} href={`/${n[0]}`} aria-current={path === n[0] ? 'page' : undefined}><Icon n={n[2]} />{n[1]}{n[0] === 'findings' && !!finds.data?.length && <span className="n">{finds.data.length}</span>}</Link> : <hr key={i} />)}</nav>
      <main>{children}</main>
    </div><Tip />
    {asking && domain && <AskPhone {...asking} domain={domain} close={ok => { asking.done(ok); setAsking(null); }} />}
    {asking && !domain && <Ask {...asking} close={ok => { asking.done(ok); setAsking(null); }} />}
  </C.Provider>;
}
/** The same question on the plain LAN address, where the phone answers it. */
function AskPhone({why, open, domain, close}: {why: string; open: boolean; domain: string; close: (ok: boolean) => void}) {
  const [err, set] = useState(''), [a, setA] = useState<any>(null);
  useEffect(() => { if (!a) return; const t = setInterval(async () => { const r = await api(`/auth/approval/${a.approval}`).catch(() => null); if (!r || r.state === 'waiting') return; if (r.state === 'approved') return close(true); setA(null); set(r.state === 'refused' ? 'The phone refused.' : 'Nobody answered on the phone in time.'); }, 1500); return () => clearInterval(t); }, [a]); // eslint-disable-line
  if (open) return <Dialog title="Open contents at your domain" close={() => close(false)}><p className="dim">This address is not encrypted, so the key to your decrypted traffic never goes over it.</p><div className="row" style={{marginTop: 18}}><a className="btn" href={domain + location.pathname + location.search}>Open there</a><button className="btn o" onClick={() => close(false)}>Cancel</button></div></Dialog>;
  return <Dialog title={a ? 'Pick this number on your phone' : 'Is it you?'} close={() => close(false)}>{a ? <><div className="mono" style={{fontSize: 64, fontWeight: 600, lineHeight: 1.2, padding: '12px 0'}}>{a.number}</div><p className="dim">Open Backchatter on the phone, then Server.</p></> : <p className="dim">{why.replace('passkey', 'phone')}</p>}
    {err && <p className="c-stop" role="alert" style={{marginTop: 10}}>{err}</p>}
    <div className="row" style={{marginTop: 18}}>{!a && <button className="btn" autoFocus onClick={() => { set(''); byPhone().then(setA).catch(e => set(reason(e))); }}><Icon n="smartphone" /> Ask my phone</button>}<button className="btn o" onClick={() => close(false)}>Cancel</button></div></Dialog>;
}
function Ask({why, open, close}: {why: string; open: boolean; close: (ok: boolean) => void}) {
  const [err, set] = useState(''), [need, setNeed] = useState<any>(null), [key, setKey] = useState(''), [busy, setBusy] = useState(false);
  const run = async () => { setBusy(true); set(''); try { const p = await prove(); if (!open) return close(true); if (p.key) { await unlockWith(p.key); return close(true); } setNeed(p); } catch (e) { set(reason(e)); } finally { setBusy(false); } };
  return <Dialog title={need ? 'Type the contents key' : open ? 'Unlock decrypted contents' : 'Is it you?'} close={() => close(false)}>
    <p className="dim">{need ? 'This passkey can’t open the contents yet. The key is on the sheet you saved during setup.' : why}</p>
    {need && <input className="fd mono" style={{marginTop: 14}} autoFocus autoComplete="off" spellCheck={false} aria-label="Contents key" value={key} onChange={e => setKey(e.target.value)} />}
    {err && <p className="c-stop" role="alert" style={{marginTop: 10}}>{err}</p>}
    <div className="row" style={{marginTop: 18}}>{need ? <button className="btn" disabled={!key.trim()} onClick={async () => { try { await unlockWith(key, need); close(true); } catch (e) { set(reason(e)); } }}>Unlock</button>
      : <button className="btn" autoFocus disabled={busy} onClick={run}><Icon n="fingerprint" /> Use a passkey</button>}<button className="btn o" onClick={() => close(false)}>Cancel</button></div></Dialog>;
}
function Find() {
  const [q, set] = useState(''), [res, setRes] = useState<any[] | null>(null), box = useRef<HTMLDivElement>(null);
  useEffect(() => { if (q.trim().length < 2) return setRes(null); const c = new AbortController(); const t = setTimeout(() => api(`/search?q=${encodeURIComponent(q)}`, {signal: c.signal}).then(setRes).catch(() => {}), 200); return () => { clearTimeout(t); c.abort(); }; }, [q]);
  const shut = () => { set(''); setRes(null); };
  return <div className="find" ref={box} onBlur={e => { if (!box.current?.contains(e.relatedTarget)) setRes(null); }}><Icon n="search" /><input placeholder="Search everything collected" aria-label="Search everything collected" value={q} onChange={e => set(e.target.value)} />
    {res && <div className="res">{res.map((r, i) => <Link key={i} className="li" href={go(r.page, r.ref)} onClick={shut}><Icon n={r.icon} /><span><b className="brk">{r.title}</b><small>{r.detail}</small></span></Link>)}{!res.length && <div className="pad dim">Nothing collected matches that.</div>}</div>}</div>;
}
function Tip() {
  useEffect(() => { const tip = document.querySelector<HTMLElement>('.tip')!;
    const f = (e: PointerEvent) => { const t = (e.target as Element).closest?.<HTMLElement>('[data-tip]'); tip.textContent = t?.dataset.tip ?? ''; if (t) { tip.style.left = Math.min(innerWidth - tip.offsetWidth - 8, e.clientX + 12) + 'px'; tip.style.top = (e.clientY > innerHeight - 60 ? e.clientY - 38 : e.clientY + 16) + 'px'; } };
    document.addEventListener('pointermove', f); return () => document.removeEventListener('pointermove', f); }, []);
  return <div className="tip" />;
}
