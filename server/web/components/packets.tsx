'use client';
import {useEffect, useRef, useState} from 'react';
import {api, ApiError, qs, raw, useData, useLive} from '@/lib/api';
import {appName, date, keep, num, plural, size, span, time} from '@/lib/format';
import {attempt, Empty, Icon, KV, State} from './ui';
import {useShell} from './shell';
import {Decrypted} from './keys';

export const WHY = 'Packets can hold anything your apps sent, so they open for 5 minutes after you prove it’s you.';
/** Asks for the passkey first, then lets the browser write the file itself. It can be far larger than its memory. */
export const savePcap = (q: Record<string, any>) => attempt(async () => {
  const n = await api(`/packets/pcap${qs({...q, check: true})}`, {why: WHY}), a = document.createElement('a');
  a.href = `/api/packets/pcap${qs(q)}`; a.download = ''; a.click();
  return n;
}, 'The download has started.');

let shown = false;  // once opened, the next connection opens by itself
type Page = {packets: any[]; gaps: {before: string; lost: number}[]; more: boolean};
export function Packets({id}: {id: string}) {
  const q = useData(`/packets/flows/${id}`), [now, setNow] = useState<any>(null), n = {...q.data, ...now}, [p, setP] = useState<Page | null>(null), [err, setErr] = useState(''), [sel, setSel] = useState<string | null>(null), [text, setText] = useState(false), busy = useRef(false), again = useRef(false);
  const url = (o: any = {}) => `/packets/flows/${id}/list${qs(o)}`;
  const open = async (o = {}, quiet = false) => { setErr(''); try { setP(await (quiet ? raw : api)(url(o), {why: WHY})); setSel(null); shown = true; } catch (e: any) { if (e.status === 428) shown = false; else setErr(e.message); } };
  const add = async (quiet: boolean) => {  // the packets after the last one on screen
    if (!p || busy.current) { again.current = true; return; }
    busy.current = true;
    try { const x: Page = await (quiet ? raw : api)(url({after: p.packets.at(-1)?.id}), {why: WHY}); setP({packets: [...p.packets, ...x.packets], gaps: [...p.gaps, ...x.gaps], more: x.more}); }
    catch (e) { if (e instanceof ApiError && e.status === 428) setP({...p, more: true}); } finally { busy.current = false; }
  };
  useEffect(() => { if (shown && q.data?.stored) open({}, true); }, [!!q.data?.stored]); // eslint-disable-line
  useEffect(() => { if (again.current && p && !p.more) { again.current = false; add(true); } }, [p]); // eslint-disable-line
  useLive(m => {
    const f = m.type === 'packets' && m.flows.find((x: any) => x.id === id);
    if (!f) return;
    setNow({packets: f.packets, bytes: f.bytes, last: f.last, stored: f.packets});
    if (p && !p.more) p.packets.length < 2000 ? add(true) : setP({...p, more: true});
  });
  if (!q.data) return q.error ? <><h3>Packets</h3><p className="c-stop">{q.error}</p></> : null;
  const t0 = n.first ?? q.data.first ?? p?.packets[0]?.at, lost = new Map(p?.gaps.map(g => [g.before, g.lost]));
  return <><h3>Packets {n.packets > 0 && <span>{num(n.packets)}, {size(n.bytes)}</span>}</h3>
    {!n.packets ? <p className="dim">None came with this connection. Turn on whole packets in the app.</p> : !n.stored ? <p className="dim">They were deleted. Cleaning says how long packets are kept.</p> : <>
      {n.waiting && <p className="c-wait" style={{marginBottom: 8}}>Some of them have not arrived yet.</p>}{err && <p className="c-stop" role="alert" style={{marginBottom: 8}}>{err}</p>}
      <div className="row">{!p && <button className="btn" onClick={() => open()}><Icon n="eye" /> Show packets</button>}<button className="btn o" aria-expanded={text} onClick={() => setText(!text)}><Icon n={text ? 'chevron-up' : 'lock-open'} /> Decrypted</button><button className="btn o" onClick={() => savePcap({record: id})}><Icon n="download" /> Download pcap</button>
        {p && n.stored > 200 && <><button className="link" onClick={() => open()}>First</button><button className="link" onClick={() => open({end: true})}>Last</button></>}</div>
      {text && <Decrypted id={id} count={n.stored} />}
      {p && <div className="sbs" style={{maxHeight: 340, overflow: 'auto', marginTop: 10, borderBottom: '1px solid var(--line)'}}><table><thead><tr><th style={{position: 'sticky'}}>Second</th><th style={{position: 'sticky'}}>Way</th><th className="r" style={{position: 'sticky'}}>Bytes</th><th style={{position: 'sticky'}}>What</th></tr></thead>
        {p.packets.map(x => <tbody key={x.id}>{lost.has(x.id) && <tr><td colSpan={4} className="c-wait">{plural(lost.get(x.id)!, 'packet')} lost here</td></tr>}
          <tr data-k="" aria-selected={sel === x.id} onClick={() => setSel(x.id)}><td className="mono" data-tip={`${date(x.at / 1e3)}, ${time(x.at / 1e3, true)}`}>{((x.at - t0) / 1e6).toFixed(3)}</td><td>{x.out ? 'Out' : 'In'}</td><td className="r mono">{num(x.length)}</td><td className="brk"><button className="link" style={{color: 'inherit', fontWeight: 400, whiteSpace: 'normal', height: 'auto', textAlign: 'left', padding: 0}}>{x.summary || x.proto}</button>{' '}<span className="mono dim">{x.flags.join(' ') || (x.proto !== 'TCP' && x.summary ? x.proto : '')}</span></td></tr></tbody>)}</table></div>}
      {p?.more && <button className="btn o" style={{marginTop: 10}} onClick={() => add(false)}>Show more</button>}
      {sel && <Packet id={sel} />}</>}</>;
}
function Packet({id}: {id: string}) {
  const q = useData(`/packets/one/${id}`), d = q.data;
  if (!d || d.id !== id) return <State of={q} what="This packet didn’t open" />;
  return <><h3>Packet <span>{date(d.at / 1e3)}, {time(d.at / 1e3, true)}.{String(Math.floor(d.at % 1e6)).padStart(6, '0')}</span></h3>
    {d.kept < d.length && <p className="c-wait">The phone kept {num(d.kept)} of {num(d.length)} bytes.</p>}
    <div className="mono" role="img" aria-label="Bytes as hex and as text" style={{fontSize: 13, lineHeight: '19px', maxHeight: 300, overflow: 'auto', background: 'var(--p1)', borderRadius: 8, padding: 12, whiteSpace: 'pre'}}><Bytes hex={d.hex} start={d.start} /></div>
    {d.start > 0 && d.start < d.kept && <p className="dim" style={{fontSize: 13, marginTop: 6}}>The headers are grey. What follows is the contents.</p>}
    {d.layers.map((l: any, i: number) => <div key={i}><h3>{l.name} <span>byte {l.at} to {l.at + l.n - 1}</span></h3><KV of={Object.fromEntries(Object.entries(l.fields).map(([k, v]) => [k, v == null ? null : <span key={k} className="mono">{String(v)}</span>]))} /></div>)}</>;
}
/** Eight bytes a line: position, hex, text */
function Bytes({hex, start}: {hex: string; start: number}) {
  const b = hex.match(/../g) ?? [], out: any[] = [];
  const part = (at: number, sep: string, f: (h: string) => string) => {
    const row = b.slice(at, at + 8).map(f), cut = Math.min(8, Math.max(0, start - at)), gap = sep && cut > 0 && cut < row.length ? sep : '';
    return <><span className="dim">{row.slice(0, cut).join(sep)}{gap}</span>{row.slice(cut).join(sep)}</>;
  };
  for (let i = 0; i < b.length; i += 8) out.push(<div key={i}><span className="dim">{i.toString(16).padStart(4, '0')}</span>{'  '}{part(i, ' ', h => h)}{' '.repeat((8 - Math.min(8, b.length - i)) * 3 + 2)}{part(i, '', h => { const v = parseInt(h, 16); return v > 31 && v < 127 ? String.fromCharCode(v) : '·'; })}</div>);
  return <>{out}</>;
}

/** Connections whose record hasn't come yet, with counts that move while packets arrive */
export function useOpen(device: string) {
  const q = useData<any[]>(`/packets/open${qs({device})}`), [list, set] = useState<any[]>([]), gone = useRef(new Set<string>());  // a count may arrive just after the record that ends it
  useEffect(() => { if (q.data) set(q.data); }, [q.data]);
  useEffect(() => { const t = setInterval(q.reload, 30_000); return () => clearInterval(t); }, [q.reload]);
  useLive(m => {
    if (m.type === 'records') { for (const r of m.records) if (r.kind === 'flow') gone.current.add(r.id); set(v => (v.some(x => gone.current.has(x.id)) ? v.filter(x => !gone.current.has(x.id)) : v)); }
    if (m.type !== 'packets' || (device && m.device !== device)) return;
    set(v => {
      const by = new Map(v.map(x => [x.id, x]));
      for (const f of m.flows) f.ended || gone.current.has(f.id) ? by.delete(f.id) : f.last > (Date.now() - 6e5) * 1e3 && by.set(f.id, {...f, device: m.device});
      return [...by.values()].sort((a, b) => b.first - a.first).slice(0, 200);
    });
  });
  return list;
}
export function OpenNow({list, sel, set}: {list: any[]; sel: string | null; set: (id: string) => void}) {
  if (!list.length) return <Empty title="Nothing is open now">Turn on whole packets in the app. Connections then appear here while they run.</Empty>;
  return <div className="scroll wide"><table><thead><tr><th>Address</th><th className="opt">App</th><th className="opt">Last packet</th><th className="r opt">Open for</th><th className="r">Packets</th><th className="r">Data</th></tr></thead><tbody>{list.map(x => <tr key={x.device + x.id} data-k="" aria-selected={sel === x.id} onClick={() => set(x.id)}>
    <td className="mono brk"><button className="link" style={{fontWeight: 400, color: 'inherit'}}>{x.host ?? 'No name yet'}</button></td><td className="opt">{appName(x.app)}</td><td className="mono opt">{time(x.last / 1e3, true)}</td><td className="r mono opt">{span((x.last - x.first) / 1e6)}</td><td className="r mono">{num(x.packets)}</td><td className="r mono">{size(x.bytes)}</td></tr>)}</tbody></table>
    <div className="pad dim">Each stays here until it ends, or until nothing moved for 10 minutes.</div></div>;
}
export function OpenPanel({f}: {f: any}) {
  const s = useShell();
  return <div className="pad"><h2 className="brk">{f.host ?? 'No name yet'}</h2><p className="dim">{appName(f.app)} {s.name(f.device)}, open since {time(f.first / 1e3, true)}</p><Packets id={f.id} /></div>;
}

const DAYS = [1, 3, 7, 14, 30], GB = [5, 10, 20, 50, 100, 250, 500];
/** On the Cleaning page */
export function PacketKeep() {
  const q = useData('/packets/storage'), d = q.data;
  if (!d) return <State of={q} />;
  const put = async (o: any) => { await attempt(() => api('/packets/storage', {method: 'PUT', body: {days: d.days, bytes: d.bytes, ...o}, why: 'This decides which packets are deleted.'}), 'Saved. What is over the limit goes within seconds.'); q.reload(); };
  const pick = (all: number[], v: number) => [...new Set([...all, v])].sort((a, b) => a - b);
  return <div className="pad" style={{borderTop: '1px solid var(--line)', maxWidth: 620}}><div className="h3" style={{marginTop: 4}}>Whole packets <span>{size(d.used)} of {size(d.bytes)}</span></div>
    <div role="meter" aria-label="Space used by packets" aria-valuemin={0} aria-valuemax={d.bytes} aria-valuenow={Math.min(d.used, d.bytes)} style={{height: 6, borderRadius: 3, background: 'var(--p2)', overflow: 'hidden'}}><div style={{height: '100%', width: `${Math.min(100, d.used / d.bytes * 100)}%`, background: 'var(--ink)'}} /></div>
    <div className="row" style={{margin: '12px 0'}}><label className="row n">Keep for <select className="fd" aria-label="Keep packets for" value={d.days} onChange={e => put({days: +e.target.value})}>{pick(DAYS, d.days).map(x => <option key={x} value={x}>{x === 1 ? '1 day' : keep(x)}</option>)}</select></label>
      <label className="row n">and at most <select className="fd" aria-label="Most space for packets" value={d.bytes} onChange={e => put({bytes: +e.target.value})}>{pick(GB.map(x => x * 1e9), d.bytes).map(x => <option key={x} value={x}>{x / 1e9} GB</option>)}</select></label></div>
    {d.room < d.bytes ? <p className="c-wait">The disk is nearly full, so packets may take only {size(d.room)}.</p> : d.full && <p className="c-wait">The limit is reached. The oldest packets are being deleted.</p>}
    <p className="dim">The oldest go first. Packets of connections held as evidence stay{d.evidence > 0 && `, now ${size(d.evidence)}`}. Nightly backups leave packets out.</p></div>;
}
