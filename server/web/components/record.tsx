'use client';
import {useEffect, useState} from 'react';
import {api, download, useData} from '@/lib/api';
import {appName, size, stamp, time, truthy} from '@/lib/format';
import {AddTo, attempt, Dialog, Empty, Icon, KV, SEV, State, To} from './ui';
import {LinkBody, Over} from './links';
import {Packets} from './packets';
import {Track} from './track';
import {useShell} from './shell';

export const KIND: Record<string, [string, string, string]> = {
  flow: ['Connection', 'arrow-left-right', 'traffic'], http: ['Request', 'lock-open', 'traffic'], app: ['App record', 'package', 'apps'], 'app.change': ['App change', 'package', 'apps'],
  'app.use': ['App use', 'smartphone', 'history'], cert: ['Certificate', 'key-round', 'traffic'], server: ['Server', 'server', 'traffic'], 'tower.seen': ['Tower reading', 'radio-tower', 'towers'],
  'tower.alert': ['Tower alert', 'triangle-alert', 'towers'], 'sat.seen': ['Satellite reading', 'satellite', 'satellites'], 'sat.fix': ['Position fix', 'satellite', 'satellites'],
  'sat.alert': ['Satellite alert', 'triangle-alert', 'satellites'], 'wifi.seen': ['Wi-Fi reading', 'wifi', 'wifi'], 'wifi.alert': ['Wi-Fi alert', 'triangle-alert', 'wifi'], 'wifi.link': ['Wi-Fi connection', 'wifi', 'wifi'], 'ble.seen': ['Bluetooth reading', 'bluetooth', 'bluetooth'], 'nfc.read': ['NFC read', 'nfc', 'nfc'],
  'nfc.reader': ['NFC reader', 'nfc', 'nfc'], 'nfc.tag': ['NFC tag', 'nfc', 'nfc'], capture: ['Radio recording', 'audio-lines', 'radio'], 'board.job': ['Board job', 'cpu', 'timeline'],
  event: ['Event', 'flag', 'timeline'], 'tool.run': ['Tool run', 'scan-search', 'timeline'], alert: ['Alert', 'bell', 'timeline'], session: ['Capture sequence', 'clapperboard', 'live'], finding: ['Finding', 'list-checks', 'findings'],
};
export const kindOf = (k: string) => KIND[k] ?? [k, 'circle', 'timeline'];
export const titleOf = (r: any): string => {
  const b = r.body ?? {};
  return r.kind === 'flow' ? r.host ?? b.ip ?? 'Unnamed server' : r.kind === 'http' ? `${b.method} ${r.host}${b.path ?? ''}` : r.kind === 'app.use' ? `${appName(r.app) || 'Screen'} ${String(b.action).replace('_', ' ')}`
    : r.kind === 'app.change' ? `${appName(r.app)} ${b.what ?? 'changed'}` : r.kind === 'tool.run' ? b.title ?? b.tool ?? 'Tool run' : b.title ?? b.name ?? b.ssid ?? b.operator ?? (r.host || r.app) ?? kindOf(r.kind)[0];
};
const WORDS: Record<string, string> = {app: 'App', version: 'Version', ip: 'Address', port: 'Port', proto: 'Protocol', tls: 'Encryption', status: 'Answer', type: 'Content type', category: 'Kind of app', mcc: 'Country code', mnc: 'Network code',
  tac: 'Area code', cid: 'Cell', dbm: 'Signal', radio: 'Radio', operator: 'Operator', ssid: 'Name', bssid: 'Hardware', channel: 'Channel', security: 'Security', uid: 'Number', chip: 'Chip', signer: 'Signer', installer: 'Installed from', freq: 'Frequency', rate: 'Samples a second'};
const word = (k: string) => WORDS[k] ?? (k[0].toUpperCase() + k.slice(1)).replace(/_/g, ' ');
const SKIP = new Set(['title', 'detail', 'host', 'path', 'method', 'out', 'in', 'ms', 'tracker', 'screen', 'browser', 'ndef', 'name', 'steps', 'fields', 'link']);
const show = (k: string, v: any) => (Array.isArray(v) ? v.map(x => (typeof x === 'object' ? JSON.stringify(x) : String(x))).join(', ') : typeof v === 'object' && v ? JSON.stringify(v) : typeof v === 'boolean' ? (v ? 'Yes' : 'No') : k === 'dbm' ? `${v} dBm` : String(v));

export function Facts({r}: {r: any}) {
  const b = r.body, f: Record<string, any> = {};
  if (b.out != null) f.Sent = size(b.out);
  if (b.in != null) f.Received = size(b.in);
  if (b.ms != null) f.Took = `${b.ms} ms`;
  if (truthy(b.tracker)) f.Tracker = <span className="c-leak">{b.tracker === true ? 'Yes' : b.tracker}</span>;
  if (r.kind === 'flow') f['Went over'] = <Over link={b.link} />;
  if (b.screen != null) f.Screen = b.screen ? 'On' : 'Off';
  for (const [k, v] of Object.entries(b)) if (!SKIP.has(k) && v != null && v !== '') f[word(k)] = show(k, v);
  for (const [k, v] of Object.entries(r.kind === 'nfc.read' ? b.fields ?? {} : {})) f[k] = show(k, v);
  if (r.lat != null) f.Place = <><span className="mono">{r.lat.toFixed(4)}, {r.lon.toFixed(4)}</span>{r.rounded_m && `, rounded to ${r.rounded_m >= 1000 ? r.rounded_m / 1000 + ' km' : r.rounded_m + ' m'}`}</>;
  return <KV of={f} />;
}
const Part = ({name, v}: {name: string; v: any}) => {
  if (!v) return null;
  const heads = Array.isArray(v.headers) ? v.headers.map((h: any) => `${h.name}: ${h.value}`) : Object.entries(v.headers ?? {}).map(([k, x]) => `${k}: ${x}`);
  let body = typeof v.body === 'string' ? v.body : v.body == null ? '' : JSON.stringify(v.body);
  try { body = JSON.stringify(JSON.parse(body), null, 2); } catch {}
  return <><h3>{name}</h3><pre className="code">{heads.join('\n')}{heads.length && body ? '\n\n' : ''}{body}</pre></>;
};
export function RecordPanel({id, back}: {id: string; back?: () => void}) {
  const s = useShell(), q = useData(`/records/${id}`), r = q.data, [add, setAdd] = useState(false);
  useEffect(() => { if (r?.sealed) q.reload(); }, [s.unlocked]); // eslint-disable-line
  if (!r || r.id !== id) return <State of={q} what="Not stored any more" />;
  const t = titleOf(r), K = kindOf(r.kind);
  return <div className="pad">{back && <button className="link" style={{margin: '-4px 0 4px -4px'}} onClick={back}><Icon n="arrow-left" /> Back</button>}
    <h2 className="brk">{t}</h2><p className="dim">{r.app && r.kind !== 'app.use' && <><To page="apps" r={r.app}>{appName(r.app)}</To>{' '}</>}{s.name(r.device)}, {stamp(r.at)}</p>{r.body.detail && <p style={{marginTop: 8}}>{r.body.detail}</p>}
    <h3>{K[0]}</h3>{r.kind === 'wifi.link' ? <LinkBody key={r.id} id={r.id} /> : <Facts r={r} />}
    {r.sealed && <>{r.locked ? <><h3>Contents</h3><div className="warn" style={{margin: 0}}><b><Icon n="lock" /> Locked</b>Encrypted on the phone. The server can’t read it until you use a passkey.<div style={{marginTop: 10}}><button className="btn" onClick={s.unlock}><Icon n="fingerprint" /> Unlock</button></div></div></>
      : r.contents?.error ? <><h3>Contents</h3><p className="c-stop">{r.contents.error}.</p></> : <><Part name="Request" v={r.contents?.req} /><Part name="Answer" v={r.contents?.res} /><p className="dim" style={{marginTop: 8, fontSize: 13}}>Locks again at {time(s.unlocked || Date.now() + 9e5)}.</p></>}</>}
    {r.kind === 'flow' && <Track what="flow" id={r.id} like={r} />}
    {r.kind === 'flow' && <Packets key={r.id} id={r.id} />}
    {r.kind === 'http' && !r.sealed && <p className="dim" style={{marginTop: 12}}>The phone sent no contents with this request.</p>}
    {r.files.length > 0 && <><h3>Files</h3>{r.files.map((f: any) => <div key={f.sha} className="row n" style={{padding: '6px 0', borderTop: '1px solid var(--line)'}}><span className="grow"><span className="mono">{f.sha.slice(0, 12)}</span> <span className="dim">{f.parent ? 'edited copy, ' : ''}{size(f.size)}</span></span>{f.complete ? <button className="link" onClick={() => attempt(() => download(`/files/${f.sha}`, f.sha.slice(0, 12)))}>Download</button> : <span className="dim">Not arrived yet</span>}</div>)}</>}
    {r.findings.length > 0 && <><h3>Findings</h3>{r.findings.map((f: any) => <p key={f.id}><Icon n={SEV[f.severity][1]} c={`c-${f.severity}`} /> <To page="findings" r={f.id}>{f.title}</To></p>)}</>}
    {r.near.length > 0 && <><h3>Around the same time <span>2 minutes either side</span></h3>{r.near.map((n: any) => <div key={n.id} className="row n" style={{padding: '5px 0', borderTop: '1px solid var(--line)'}}><span className="mono dim">{time(n.at, true)}</span><span className="brk">{titleOf(n)}</span></div>)}</>}
    <div className="row" style={{marginTop: 16}}><AddTo of={{ref_kind: 'record', ref: r.id, title: t.slice(0, 300)}} /><button className="btn o" onClick={() => setAdd(true)}><Icon n="plus" /> Write a finding</button>
      <button className="btn o" onClick={async () => { await attempt(() => api(`/records/${r.id}`, {method: 'PATCH', body: {evidence: !r.evidence}}), r.evidence ? 'Its normal cleaning date applies again.' : 'Kept. No cleaning rule removes it.'); q.reload(); }}><Icon n="bookmark" /> {r.evidence ? 'Stop keeping' : 'Keep'}</button></div>
    {add && <NewFinding r={r} close={() => setAdd(false)} done={q.reload} />}</div>;
}
export const AREAS: Record<string, string> = {STORAGE: 'Storage', CRYPTO: 'Cryptography', AUTH: 'Sign-in', NETWORK: 'Network', PLATFORM: 'Android features', CODE: 'Code', RESILIENCE: 'Tampering', PRIVACY: 'Privacy'};
function NewFinding({r, close, done}: {r: any; close: () => void; done: () => void}) {
  const [f, set] = useState({title: '', detail: '', severity: 'wait', area: 'NETWORK', next: ''}), up = (k: string) => (e: any) => set({...f, [k]: e.target.value});
  return <Dialog title="Write a finding" close={close}><form onSubmit={async e => { e.preventDefault(); if (await attempt(() => api('/findings', {method: 'POST', body: {...f, app: r.app, target: r.host, evidence: [r.id]}}), 'Added to Findings.')) { done(); close(); } }}>
    <label className="l"><b>What is wrong?</b><input className="fd" required autoFocus value={f.title} onChange={up('title')} /></label><label className="l"><b>Details</b><textarea className="fd" rows={3} value={f.detail} onChange={up('detail')} /></label>
    <div className="row" style={{marginTop: 16}}><select className="fd" aria-label="Severity" value={f.severity} onChange={up('severity')}>{Object.entries(SEV).map(([k, v]) => <option key={k} value={k}>{v[0]}</option>)}</select><select className="fd" aria-label="Area" value={f.area} onChange={up('area')}>{Object.entries(AREAS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></div>
    <label className="l"><b>What to do</b><input className="fd" value={f.next} onChange={up('next')} /></label><div className="row" style={{marginTop: 18}}><button className="btn">Add finding</button><button type="button" className="btn o" onClick={close}>Cancel</button></div></form></Dialog>;
}
