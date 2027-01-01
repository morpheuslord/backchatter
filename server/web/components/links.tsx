'use client';
import {useEffect, useRef, useState, type ReactNode} from 'react';
import {api, qs, useData, useLive} from '@/lib/api';
import {appName, date, num, plural, size, span, time, truthy} from '@/lib/format';
import {attempt, Chips, Icon, KV, State, To} from './ui';
import {useShell} from './shell';

// The phone's own connections: one entry each time it joined a Wi-Fi network, and one a day for mobile data.
const zone = Intl.DateTimeFormat().resolvedOptions().timeZone;
const at = (t: any) => `${date(t)}, ${time(t, true)}`;
const line = {padding: '6px 0', borderTop: '1px solid var(--line)'};
const WHY: Record<string, string> = {lost: 'The connection was lost', changed: 'Moved to another access point'};
const open = (x: any) => x.security?.toLowerCase() === 'open', wep = (x: any) => x.security?.toLowerCase() === 'wep';
/** What is unsafe about a network, only where the phone said so. */
const risk = (x: any) => [open(x) && 'Open, no password', wep(x) && 'WEP, easily broken', x.portal === true && 'Sign-in page'].filter(Boolean).join('. ');
const title = (x: any) => x.what === 'wifi' ? x.ssid || 'Hidden name' : x.what === 'mobile' ? 'Mobile data' : x.what === 'unsent' ? 'Wi-Fi, details not sent' : 'Not known';
const icon = (x: any) => x.what === 'mobile' ? 'smartphone' : x.what === 'none' ? 'circle-help' : risk(x) ? 'wifi-off' : 'wifi';
const dayOf = (x: any) => date(`${x.day}T12:00`, {day: 'numeric', month: 'short', year: 'numeric'});

/** Loads again when something arrives that changes a connection, and now and then while one lasts. */
function useMoving(path: string, lasts: (d: any) => boolean) {
  const s = useShell(), q = useData(path), due = useRef<any>(0), go = useRef(q.reload), on = !!q.data && lasts(q.data);
  go.current = q.reload;
  useLive(m => { if (m.type === 'records' && (!s.device || m.device === s.device) && m.kinds?.some((k: string) => k === 'wifi.link' || k === 'flow' || k === 'http')) due.current ||= setTimeout(() => { due.current = 0; go.current(); }, 1500); });
  useEffect(() => () => { clearTimeout(due.current); due.current = 0; }, []);
  useEffect(() => { if (!on) return; const t = setInterval(() => go.current(), 30_000); return () => clearInterval(t); }, [on]);
  return q;
}
let wide = false;  // stays open when you come back from one connection
export function Links({pick}: {pick: (key: string) => void}) {
  const s = useShell(), path = `/wifi/links${qs({device: s.device, zone})}`, q = useMoving(path, d => d.links.some((x: any) => x.state === 'on')), [all, setAll] = useState(wide), [more, setMore] = useState<{path: string; rows: any[]; next: string | null} | null>(null);
  const old = more?.path === path ? more : null, first: any[] = q.data?.links ?? [], had = new Set(first.map(x => x.key)), L = [...first, ...(old?.rows ?? []).filter(x => !had.has(x.key))], next = old ? old.next : q.data?.next, flip = (v: boolean) => { wide = v; setAll(v); };
  return <div style={{borderBottom: '1px solid var(--line)'}}><div className="pad h3" style={{margin: 0, paddingBottom: 6}}>How the phone was online{(L.length > 3 || all) && <button className="link" style={{height: 20}} onClick={() => flip(!all)}>{all ? 'Show fewer' : 'Show all'}</button>}</div><State of={q} />
    {(all ? L : L.slice(0, 3)).map(x => { const bad = risk(x); return <button key={x.key} className="li" onClick={() => pick(x.key)}><Icon n={icon(x)} c={x.state === 'on' ? 'c-ok' : bad ? 'c-wait' : ''} /><span><b className="brk">{title(x)}</b>
      <small>{x.what === 'wifi' ? `Joined ${at(x.at)}` : x.what === 'unsent' ? `Last used ${at(x.at)}` : dayOf(x)}</small>{x.what === 'wifi' && <small>{x.state === 'on' ? <span className="c-ok">Connected now{x.signal && `, ${x.signal[1]} dBm`}</span> : x.state === 'left' ? `Left ${at(x.left)}` : `Last heard of ${at(x.heard)}`}</small>}{bad && <small><span className="c-wait">{bad}</span></small>}</span>
      <span className="mono dim" style={{textAlign: 'right', whiteSpace: 'nowrap'}}>{size(x.sums.out + x.sums.in)}<small>{plural(x.sums.n, 'connection')}</small>{x.sums.blocked > 0 && <small><span className="c-stop">{num(x.sums.blocked)} blocked</span></small>}</span></button>; })}
    {all && next && <div className="pad"><button className="btn o" onClick={() => attempt(async () => { const r = await api(`${path}&before=${encodeURIComponent(next)}`); setMore({path, rows: [...(old?.rows ?? []), ...r.links], next: r.next}); })}>Show older</button></div>}
    {q.data && !L.length && <p className="pad dim" style={{paddingTop: 0}}>None yet. In the app, turn on network activity and sending Wi-Fi to this server.</p>}</div>;
}
function Signal({of, from, to, now}: {of: [number, number][]; from: number; to: number; now: boolean}) {
  const W = Math.max(1000, to - from), X = (t: number) => 30 + Math.max(0, Math.min(1, (t - from) / W)) * 310, Y = (v: number) => 92 - Math.max(0, Math.min(1, (v + 100) / 70)) * 84, steps = of.slice(1).map(([t], i) => t - of[i][0]).sort((a, b) => a - b), gap = Math.max(6e4, 4 * (steps[steps.length >> 1] ?? 0));
  const path = of.map(([t, v], i) => `${i && t - of[i - 1][0] < gap ? 'L' : 'M'}${X(t).toFixed(1)} ${Y(v).toFixed(1)}h.01`).join(''), S = W / 48, tick = (t: number) => (W > 864e5 ? `${date(t)} ${time(t)}` : time(t, true));
  return <svg viewBox="0 0 344 116" role="img" aria-label="Signal over time">{[-90, -70, -50, -30].map(v => <g key={v}><path d={`M30 ${Y(v)}H340`} stroke="var(--line)" /><text x="24" y={Y(v) + 4} textAnchor="end">{v}</text></g>)}<path d={path} fill="none" stroke="var(--ink)" strokeWidth="1.6" strokeLinecap="round" strokeLinejoin="round" />
    <text x="30" y="112">{tick(from)}</text>{W <= 864e5 && <text x="185" y="112" textAnchor="middle">{tick(from + W / 2)}</text>}<text x="340" y="112" textAnchor="end">{now ? 'now' : tick(to)}</text>
    {Array.from({length: 48}, (_, i) => { const a = from + i * S, l = of.filter(([t]) => t >= a && (t < a + S || i === 47)).map(p => p[1]), lo = Math.min(...l), hi = Math.max(...l); return l.length ? <rect key={i} x={X(a)} y="0" width={310 / 48} height="98" fill="transparent" data-tip={`${at(a)} to ${time(a + S, true)}: ${lo === hi ? lo : `${lo} to ${hi}`} dBm`} /> : null; })}</svg>;
}
/** A list that starts short. */
function Some({name, of, row}: {name: string; of: any[]; row: (x: any, i: number) => ReactNode}) {
  const [all, set] = useState(false);
  return !of.length ? null : <><h3>{name} <span>{of.length < 200 ? num(of.length) : 'the 200 busiest'}</span></h3>{(all ? of : of.slice(0, 6)).map(row)}{of.length > 6 && <button className="link" style={{marginLeft: -4}} onClick={() => set(!all)}>{all ? 'Show fewer' : `Show all ${num(of.length)}`}</button>}</>;
}
const Count = ({x}: {x: any}) => <span className="mono dim" style={{textAlign: 'right', whiteSpace: 'nowrap'}}>{size(x.out)} up<small className="sub">{size(x.in)} down</small></span>;
const Times = ({x}: {x: any}) => <>{plural(x.n, 'connection')}{x.blocked > 0 && <span className="c-stop">, {num(x.blocked)} blocked</span>}</>;

function Flows({of, n, blocked}: {of: string; n: number; blocked: number}) {
  const [f, setF] = useState('all'), path = `/wifi/links/${encodeURIComponent(of)}/flows${qs({zone, blocked: f === 'blocked' || null})}`, q = useData<{flows: any[]; next: string | null}>(path), [more, setMore] = useState<{path: string; rows: any[]; next: string | null} | null>(null), go = useRef(q.reload);
  go.current = q.reload;
  const was = useRef(n);
  useEffect(() => { if (was.current !== n) { was.current = n; go.current(); } }, [n]);
  const old = more?.path === path ? more : null, first = q.data?.flows ?? [], had = new Set(first.map(x => x.id)), L = [...first, ...(old?.rows ?? []).filter(x => !had.has(x.id))], next = old ? old.next : q.data?.next;
  return <><h3>Connections <span>{num(n)}</span></h3>{blocked > 0 && <div style={{marginBottom: 8}}><Chips items={[['all', 'All'], ['blocked', 'Blocked', blocked]]} on={f} set={setF} /></div>}<State of={q} />
    {L.map(x => <div key={x.id} className="row n" style={{...line, flexWrap: 'nowrap', alignItems: 'flex-start'}}><span className="mono dim">{time(x.at, true)}</span><span className="grow" style={{flex: 1}}><To page="traffic" r={x.id} className="link brk">{x.host ?? x.body.ip ?? 'Unnamed server'}</To><small className="sub" style={{paddingLeft: 4}}>{appName(x.app)}{truthy(x.body.blocked) && <span className="c-stop">, blocked</span>}{truthy(x.body.tracker) && <span className="c-leak">, tracker</span>}</small></span><span className="mono dim" style={{whiteSpace: 'nowrap'}}>{size(Number(x.body.out ?? 0) + Number(x.body.in ?? 0))}</span></div>)}
    {next && <button className="btn o" style={{marginTop: 10}} onClick={() => attempt(async () => { const r = await api(`${path}&before=${next}`); setMore({path, rows: [...(old?.rows ?? []), ...r.flows], next: r.next}); })}>Show older</button>}</>;
}
/** One connection, whatever kind it is: what it was, its signal, and what went over it. */
export function LinkBody({id}: {id: string}) {
  const q = useMoving(`/wifi/links/${encodeURIComponent(id)}${qs({zone})}`, d => d.state === 'on'), x = q.data;
  if (!x || x.key !== id) return <State of={q} what="Not stored any more" />;
  const from = x.joined ?? +new Date(x.at), on = x.state === 'on', end = on ? Date.now() : x.left ?? x.heard, unsafe = (t: string) => <span className="c-wait">{t}</span>, S = x.sums, asked = x.requests.reduce((n: number, r: any) => n + r.n, 0);
  return <>{x.what === 'wifi' && <><KV of={{Network: x.ssid || 'Hidden name', 'Access point': x.bssid && <span className="mono">{x.bssid}</span>, Security: open(x) ? unsafe('Open. Anyone nearby can read what apps don’t encrypt') : wep(x) ? unsafe('WEP, easily broken') : !x.security || x.security === 'unknown' ? 'Not known' : x.security, 'Sign-in page': x.portal === true && unsafe('This network asked you to sign in'), Channel: x.channel > 0 && x.channel,
      Joined: at(from), Left: on ? <span className="c-ok">Connected now</span> : x.left ? at(x.left) : `Not known, last heard of ${at(x.heard)}`, Why: x.why && (WHY[x.why] ?? x.why), Lasted: `${x.state === 'quiet' ? 'At least ' : ''}${span((end - from) / 1000)}`, 'Right now': on && x.signal && `${x.signal[1]} dBm`,
      Place: x.lat != null && <><span className="mono">{x.lat.toFixed(4)}, {x.lon.toFixed(4)}</span>{x.rounded_m ? ', rounded by the phone' : ''}</>}} />
    <h3>Signal <span>dBm</span></h3>{x.readings.length ? <Signal of={x.readings} from={from} to={end} now={on} /> : <p className="dim">The phone sent no readings.</p>}</>}
    <h3>What was exchanged</h3>{S.n ? <KV of={{Sent: size(S.out), Received: size(S.in), Connections: num(S.n), Blocked: S.blocked > 0 && <span className="c-stop">{num(S.blocked)}</span>, 'Decrypted requests': asked > 0 && num(asked), First: at(S.first), Last: at(S.last)}} /> : <p className="dim">{on ? 'Nothing yet. A connection counts once it ends.' : 'Nothing the phone told this server about.'}</p>}
    <Some name="Apps" of={x.apps} row={a => <div key={a.app} className="row n" style={line}><span className="grow" style={{flex: 1}}><To page="apps" r={a.app} className="link brk">{appName(a.app)}</To><small className="sub" style={{paddingLeft: 4}}><Times x={a} />, {plural(a.servers, 'server')}</small></span><Count x={a} /></div>} />
    <Some name="Servers" of={x.servers} row={v => <div key={v.host ?? v.ip ?? ''} className="row n" style={line}><span className="grow" style={{flex: 1}}>{v.host ? <To page="traffic" r={v.host} className="link brk">{v.host}</To> : <span className="mono" style={{paddingLeft: 4}}>{v.ip ?? 'Unnamed server'}</span>}{truthy(v.tracker) && <> <span className="tag c-leak">tracker</span></>}<small className="sub" style={{paddingLeft: 4}}><Times x={v} />, {plural(v.apps, 'app')}</small></span><Count x={v} /></div>} />
    <Some name="Decrypted requests" of={x.requests} row={r => <div key={r.app + r.host} className="row n" style={line}><span className="grow" style={{flex: 1}}><To page="traffic" r={r.id} className="link brk">{r.host}</To><small className="sub" style={{paddingLeft: 4}}>{appName(r.app)}, newest {at(r.last)}</small></span><span className="mono">{num(r.n)}</span></div>} />{asked > 0 && <p className="dim" style={{fontSize: 13}}>Matched by app, server and time.</p>}
    {S.n > 0 && <Flows key={id} of={id} n={S.n} blocked={S.blocked} />}</>;
}
/** A day of mobile data, or what has no Wi-Fi record to open. */
export function LinkPanel({id, back}: {id: string; back: () => void}) {
  const what = id.split('_')[0], day = id.slice(id.lastIndexOf('_') + 1), s = useShell();
  return <div className="pad"><button className="link" style={{margin: '-4px 0 4px -4px'}} onClick={back}><Icon n="arrow-left" /> Back</button><h2>{title({what})}</h2><p className="dim">{s.name(id.slice(what.length + 1, id.lastIndexOf('_')))}{what !== 'unsent' && `, ${dayOf({day})}`}</p>
    {what === 'none' && <p style={{marginTop: 8}}>The phone didn’t say which connection these used.</p>}{what === 'unsent' && <p style={{marginTop: 8}}>The phone named this connection, but its record isn’t here.</p>}<LinkBody id={id} /></div>;
}
/** What a flow went over, for its own page. */
export const Over = ({link}: {link?: string}) => !link ? <>Not known</> : link === 'mobile' ? <>Mobile data</> : <To page="wifi" r={link}>Wi-Fi connection</To>;
