'use client';
import {useEffect, useState} from 'react';
import {api, download, qs, raw} from '@/lib/api';
import {appName, num, plural, size, time, when} from '@/lib/format';
import {attempt, Chips, Dialog, Empty, Icon} from './ui';
import {useShell} from './shell';
import {WHY} from './packets';

const STATE: Record<string, [string, string, string]> = {
  open: ['Decrypted', 'c-read', ''], missing: ['Keys missing', '', 'Import a key log that was written while this connection opened.'],
  nostart: ['Start missing', '', 'The first packets aren’t stored, so no key can be matched to it.'], misfit: ['Keys don’t fit', 'c-stop', ''],
  gap: ['Packets lost in the middle', 'c-wait', ''], quic: ['QUIC', '', 'Decrypting QUIC is not supported. The pcap can still be opened in Wireshark.'],
  heavy: ['Too much work', 'c-wait', 'Opening it takes more work than any normal connection.'],
  other: ['Not TLS', '', 'It isn’t encrypted with TLS.'], new: ['Not checked yet', '', 'Its first packets are still arriving.'],
};
const dot = (t: string) => t && t.replace(/([^.])$/, '$1.');
const Mark = ({s}: {s: string}) => <span className={`tag ${STATE[s]?.[1] ?? ''}`}>{STATE[s]?.[0] ?? s}</span>;

/** Takes a key log made by any tool. `close` gets true when something was imported. */
export function ImportKeys({close}: {close: (done: boolean) => void}) {
  const [text, set] = useState(''), [file, setFile] = useState<File | null>(null), [busy, setBusy] = useState(false), [r, setR] = useState<any>(null);
  const send = async () => {
    setBusy(true);
    const v = await attempt(async () => {
      if (file && file.size > 5 * 1024 * 1024) throw new Error('A key log can have 5 MB at most.');
      return api('/packets/keys', {method: 'POST', text: file ? await file.text() : text, why: 'Keys open what your apps sent, so this needs your passkey.'});
    });
    setBusy(false);
    if (v) { setR(v); set(''); setFile(null); }
  };
  if (r) return <Dialog title="Key log imported" close={() => close(true)} wide>
    <p>{r.opened ? `${plural(r.opened, 'connection')} decrypted.` : r.matched ? 'No connection could be fully decrypted.' : 'No stored connection belongs to these keys yet.'}</p>
    <p className="dim" style={{marginTop: 6}}>{plural(r.lines, 'line')} used{r.ignored > 0 && `, ${num(r.ignored)} ignored`}.{r.waiting > 0 && ` Keys of ${plural(r.waiting, 'connection')} match nothing yet. They wait for packets for 7 days.`}{r.later > 0 && ` ${plural(r.later, 'connection')} will follow in a moment.`}</p>
    {r.failed.length > 0 && <div style={{margin: '12px -22px 0', maxHeight: 280, overflow: 'auto', borderTop: '1px solid var(--line)'}}>{r.failed.map((x: any) => <div key={x.id + x.first} className="li" style={{display: 'block', padding: '9px 22px'}}><b className="mono brk">{x.host ?? 'No name'} <Mark s={x.state} /></b><small>{dot(x.why) || STATE[x.state]?.[2]}</small></div>)}</div>}
    {(r.states.missing ?? 0) > 0 && <p className="dim" style={{marginTop: 12}}>{plural(r.states.missing, 'stored connection')} still without keys.</p>}
    <div className="row" style={{marginTop: 18}}><button className="btn" autoFocus onClick={() => close(true)}>Done</button><button className="btn o" onClick={() => setR(null)}>Import another</button></div></Dialog>;
  return <Dialog title="Import key log" close={() => close(false)} wide><form onSubmit={e => { e.preventDefault(); send(); }}>
    <p className="dim">The server decrypts every stored connection the keys belong to, whatever the app. Any tool that writes the SSLKEYLOGFILE format will do. Keys are stored encrypted and deleted with their packets.</p>
    <label className="l"><b>File</b><input type="file" className="fd" style={{padding: '5px 8px'}} accept=".log,.txt,.keylog,.keys,text/plain" onChange={e => setFile(e.target.files?.[0] ?? null)} /></label>
    {!file && <label className="l"><b>Or paste it</b><textarea className="fd mono" rows={6} spellCheck={false} autoComplete="off" placeholder="CLIENT_RANDOM 5a1f… 9c04…" value={text} onChange={e => set(e.target.value)} /></label>}
    <div className="row" style={{marginTop: 18}}><button className="btn" disabled={busy || !(file || text.trim())}>{busy ? 'Decrypting' : 'Import'}</button><button type="button" className="btn o" onClick={() => close(false)}>Cancel</button></div></form></Dialog>;
}

/** Every connection with stored packets, and whether it can be read */
export function States({sel, set}: {sel: string | null; set: (x: any) => void}) {
  const s = useShell(), [d, setD] = useState<any>(null), [only, setOnly] = useState(''), [err, setErr] = useState('');
  const load = async (quiet = false) => { try { setD(await (quiet ? raw : api)(`/packets/states${qs({device: s.device, state: only})}`, {why: WHY})); setErr(''); } catch (e: any) { if (!quiet) setErr(e.message); } };
  useEffect(() => { load(); const t = setInterval(() => load(true), 10_000); return () => clearInterval(t); }, [only, s.device]); // eslint-disable-line
  if (err) return <Empty title="This needs your passkey" act={<button className="btn o" onClick={() => load()}>Try again</button>}>{err}</Empty>;
  if (!d) return <div className="load" role="status" aria-label="Loading" />;
  const all = Object.values(d.count as Record<string, number>).reduce((a, b) => a + b, 0);
  if (!all) return <Empty title="No packets stored">Turn on whole packets in the app. Each connection then shows here whether its keys are known.</Empty>;
  return <><div className="pad" style={{paddingTop: 10, paddingBottom: 10, borderBottom: '1px solid var(--line)'}}><Chips items={[['', 'All', all], ...Object.keys(STATE).filter(k => d.count[k] || k === only).map(k => [k, STATE[k][0], d.count[k] ?? 0] as [string, string, number])]} on={only} set={setOnly} /></div>
    <div className="scroll wide"><table><thead><tr><th>Time</th><th className="opt">App</th><th>Address</th><th className="r opt">Data</th><th>State</th></tr></thead><tbody>{d.connections.map((x: any) => <tr key={x.device + x.id + x.first} data-k="" aria-selected={sel === x.id} onClick={() => set(x)}>
      <td className="mono tm">{x.first ? when(x.first / 1e3) : ''}</td><td className="opt">{appName(x.app)}</td><td className="mono brk"><button className="link" style={{fontWeight: 400, color: 'inherit'}}>{x.host ?? 'No name'}</button></td><td className="r mono opt">{size(x.bytes)}</td><td><Mark s={x.state} />{x.why && <small>{dot(x.why)}</small>}</td></tr>)}</tbody></table>
      {d.connections.length === 0 && <Empty title="Nothing matches">Choose another state.</Empty>}{d.connections.length === 300 && <div className="pad dim">The newest 300 are shown.</div>}</div></>;
}

const Body = ({b}: {b: any}) => !b.size ? null : <>{b.text != null ? pretty(b) : <pre className="code" style={{maxHeight: 300, overflow: 'auto', whiteSpace: 'pre'}}>{b.hex.match(/.{1,16}/g)?.map((l: string) => l.replace(/../g, '$& ').padEnd(26) + l.replace(/../g, h => { const v = parseInt(h, 16); return v > 31 && v < 127 ? String.fromCharCode(v) : '·'; })).join('\n')}</pre>}
  {(b.cut || b.note) && <p className="dim" style={{fontSize: 13, marginTop: 4}}>{[b.cut && `The start of ${size(b.unpacked)}.`, b.note].filter(Boolean).join(' ')}</p>}</>;
const pretty = (b: any) => { let t = b.text; if (!b.cut) try { t = JSON.stringify(JSON.parse(t), null, 2); } catch {} return <pre className="code" style={{maxHeight: 340, overflow: 'auto'}}>{t}</pre>; };
const Said = ({name, v}: {name: string; v: any}) => v ? <><h3>{name} <span>{size(v.body.size)}</span></h3>{v.headers.length > 0 && <pre className="code" style={{marginBottom: 6}}>{v.headers.map((h: string[]) => `${h[0]}: ${h[1]}`).join('\n')}</pre>}<Body b={v.body} />{v.missing && <p className="c-wait" style={{fontSize: 13, marginTop: 4}}>Part of it is missing.</p>}</> : null;

/** What a connection said, once its keys are here */
export function Decrypted({id, count}: {id: string; count: number}) {
  const [d, setD] = useState<any>(null), [err, setErr] = useState(''), [one, setOne] = useState<any>(null), [imp, setImp] = useState(false), url = `/packets/flows/${id}/plain`;
  const load = async () => { setErr(''); setOne(null); try { setD(await api(url, {why: WHY})); } catch (e: any) { setErr(e.message); } };
  useEffect(() => { load(); }, [id]); // eslint-disable-line
  const more = () => attempt(async () => { const n = Math.max(d.requests.length, d.turns.length), x = await api(`${url}${qs({skip: n})}`, {why: WHY}); setD({...d, more: x.more, requests: [...d.requests, ...x.requests], turns: [...d.turns, ...x.turns]}); });
  const pick = (i: number) => one?.i === i ? setOne(null) : attempt(async () => setOne(await api(`${url}${qs({one: i})}`, {why: WHY})));
  const [seen, setSeen] = useState(count);
  useEffect(() => { if (d) setSeen(count); }, [d]); // eslint-disable-line
  if (err) return <p className="c-stop" role="alert" style={{marginTop: 10}}>{err} <button className="link" onClick={load}>Try again</button></p>;
  if (!d) return <p className="dim" role="status" style={{marginTop: 10}}>Opening</p>;
  const about = [d.version, d.cipher, d.protocol === 'bytes' ? d.keys && 'not HTTP' : d.protocol].filter(Boolean).join(', ');
  return <div style={{marginTop: 12}}><p><Mark s={d.state} /> <span className="dim">{d.state === 'other' ? 'Not encrypted with TLS. This is what was sent.' : about}</span></p>
    {(d.why || STATE[d.state]?.[2]) && d.state !== 'other' && <p className={d.why ? STATE[d.state]?.[1] : 'dim'} style={{marginTop: 6}}>{dot(d.why) || STATE[d.state][2]}</p>}{d.note && <p className="dim" style={{marginTop: 6}}>{dot(d.note)}</p>}
    {!d.whole && <p className="c-wait" style={{marginTop: 6}}>Only the first 32 MB of this connection are opened.</p>}
    <div className="row" style={{marginTop: 8}}>{['missing', 'misfit'].includes(d.state) && <button className="btn o" onClick={() => setImp(true)}><Icon n="key-round" /> Import key log</button>}
      {d.keys && <button className="btn o" onClick={() => attempt(() => download(`/packets/flows/${id}/keylog`, 'keys.log', WHY))}><Icon n="key-round" /> Download key log</button>}{count > seen && <button className="link" onClick={load}>Show new contents</button>}</div>
    {d.keys && <p className="dim" style={{fontSize: 13, marginTop: 6}}>The pcap includes the keys, so Wireshark opens it decrypted.</p>}
    {d.requests.length > 0 && <div style={{marginTop: 10}}>{d.requests.map((x: any) => <div key={x.i} style={{borderTop: '1px solid var(--line)'}}><button className="row n" aria-expanded={one?.i === x.i} style={{border: 0, background: 'none', width: '100%', textAlign: 'left', padding: '7px 0', flexWrap: 'nowrap'}} onClick={() => pick(x.i)}>
      <span className="mono grow brk" style={{flex: 1}}>{x.method ? <><b>{x.method}</b> {x.url}</> : <span className="dim">Its request is not readable</span>}</span><span className="mono">{x.status ?? 'No answer'}</span><span className="mono dim">{size((x.req?.size ?? 0) + (x.res?.size ?? 0))}</span><Icon n={one?.i === x.i ? 'chevron-up' : 'chevron-down'} /></button>
      {one?.i === x.i && <div style={{paddingBottom: 12}}><Said name="Request" v={one.req} /><Said name="Answer" v={one.res} /></div>}</div>)}</div>}
    {d.turns.map((x: any, i: number) => <div key={i}>{x.lost !== 0 && <p className="c-wait" style={{marginTop: 10}}>{x.lost > 0 ? `${size(x.lost)} missing here` : 'Something is missing here'}</p>}<h3>{x.out ? 'Sent' : 'Received'} <span>{size(x.size)}{x.at ? `, ${time(x.at / 1e3, true)}` : ''}</span></h3><Body b={x} /></div>)}
    {d.more && <button className="btn o" style={{marginTop: 10}} onClick={more}>Show more</button>}
    {imp && <ImportKeys close={n => { setImp(false); if (n) load(); }} />}</div>;
}
