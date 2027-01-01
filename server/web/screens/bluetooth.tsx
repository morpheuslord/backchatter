'use client';
import {useEffect, useMemo, useRef, useState} from 'react';
import {qs, useData, useScan} from '@/lib/api';
import {DAY, num, plural, time, when} from '@/lib/format';
import {lay} from '@/lib/lay';
import {add, css, fc, font, ln, pt, ring, src, type Map_} from '@/lib/map';
import {Changes, changed, Fields, Raw, Unknown, unpack} from '@/components/bytes';
import {Chips, Empty, Head, Icon, KV, State} from '@/components/ui';
import {Dot, MapView} from '@/components/map';
import {useShell} from '@/components/shell';

// How far a device roughly is, from its strongest signal: about 59 dB below its own power at one metre, and the loss of a room.
const metres = (x: any) => { const tx = typeof x.tx === 'number' && x.tx >= -40 && x.tx <= 20 ? x.tx : 0; return Math.round(Math.min(100, Math.max(1, 10 ** ((tx - 59 - (x.best ?? -90)) / 27)))); };
const nameOf = (x: any) => x.name || x.tag || (x.type && x.company ? `${x.company}, ${String(x.type).toLowerCase()}` : x.type || x.company) || 'Unknown device';
const icon = (x: any) => (x.tag ? 'map-pin' : 'bluetooth');

/** The strongest signal of each minute over the last 24 hours, with a mark under it where the broadcast changed. */
function Signal({of, marks}: {of: any[]; marks: number[]}) {
  const end = Date.now(), X = (t: number) => 30 + (1 - (end - t) / DAY) * 310, Y = (v: number) => 92 - Math.max(0, Math.min(1, (v + 100) / 70)) * 84, best = new Map<number, number>();
  for (const s of of) if (s.dbm != null) best.set(+new Date(s.at), Math.max(s.dbm, best.get(+new Date(s.at)) ?? -999));
  const pts = [...best].sort((a, b) => a[0] - b[0]), line = pts.map(([t, v], i) => `${i && t - pts[i - 1][0] < 5 * 6e4 ? 'L' : 'M'}${X(t).toFixed(1)} ${Y(v).toFixed(1)}h.01`).join(''), S = DAY / 48;
  return <svg viewBox="0 0 344 122" role="img" aria-label="Signal over the last 24 hours">{[-90, -70, -50, -30].map(v => <g key={v}><path d={`M30 ${Y(v)}H340`} stroke="var(--line)" /><text x="24" y={Y(v) + 4} textAnchor="end">{v}</text></g>)}
    <path d={line} fill="none" stroke="var(--ink)" strokeWidth="1.6" strokeLinecap="round" strokeLinejoin="round" />{marks.map(t => <path key={t} d={`M${X(t).toFixed(1)} 97v7`} stroke="var(--read)" strokeWidth="2" />)}
    {[0, 6, 12, 18, 24].map(h => <text key={h} x={X(end - DAY + h * 36e5)} y="119" textAnchor={h === 0 ? 'start' : h === 24 ? 'end' : 'middle'}>{h === 24 ? 'now' : time(end - DAY + h * 36e5)}</text>)}
    {Array.from({length: 48}, (_, i) => { const a = end - DAY + i * S, l = pts.filter(([t]) => t >= a && t < a + S).map(p => p[1]), n = marks.filter(t => t >= a && t < a + S).length; return l.length ? <rect key={i} x={X(a)} y="0" width={310 / 48} height="106" fill="transparent" data-tip={`${time(a)} to ${time(a + S)}: ${Math.min(...l)} to ${Math.max(...l)} dBm${n ? `, ${plural(n, 'change')}` : ''}`} /> : null; })}</svg>;
}
function Device({x, back}: {x: any; back: () => void}) {
  const q = useData(x.id ? `/ble/${x.id}` : null), d = q.data?.address === x.address ? q.data : null, V: any[] = d?.changes ?? [], [pick, setPick] = useState<string | null>(null);
  const diff = V.map((v, i) => ({v, was: V[i + 1]?.body, of: V[i + 1] ? changed({Name: V[i + 1].body.name, ...V[i + 1].body.fields}, {Name: v.body.name ?? V[i + 1].body.name, ...v.body.fields}) : []}));
  const at = Math.max(0, V.findIndex(v => v.id === pick)), on = pick ? V[at] : null, fresh = !on && (x.live?.raw || x.live?.fields) && x.live.raw !== V[0]?.body.raw, b = fresh ? x.live : V[at]?.body, raw = unpack(b?.raw), before = fresh ? V[0]?.body : V[at + 1]?.body;
  return <div className="pad"><button className="link" style={{margin: '-4px 0 4px -4px'}} onClick={back}><Icon n="arrow-left" /> All devices</button><h2 className="brk">{nameOf(x)}</h2>
    <h3>Details</h3><KV of={{'Tag type': x.tag && <span className="c-leak">{x.tag}</span>, Kind: x.type, Maker: x.company, Yours: x.own && 'Yes', Hardware: <span className="mono">{x.address}</span>, 'Right now': x.now != null && `${x.now} dBm`, 'Best signal': x.best != null && `${x.best} dBm`,
      Distance: x.p && (x.placed ? `Within about ${Math.round(x.r)} m of this point, heard from ${x.places} spots` : `About ${x.near} m from where it was heard, direction not known`), 'First heard': time(x.first, true), 'Last heard': time(x.last, true), Place: x.lat == null && 'Not sent'}} />
    <State of={q} what="Not kept any more" />
    {d && <><h3>Signal <span>dBm, last 24 hours</span></h3><Signal of={d.signal} marks={V.slice(0, -1).map(v => +new Date(v.at))} /></>}
    {b && <><h3>What it broadcast <span>{on ? `from ${time(on.at, true)}` : fresh ? 'now' : V[0] && `since ${time(V[0].at, true)}`}</span></h3><Fields of={b.fields} /><Unknown of={b.unknown} />{raw.length > 0 && <div style={{marginTop: 10}}><Raw b={raw} was={before ? unpack(before.raw) : undefined} /></div>}{!raw.length && !b.fields && <p className="dim">The phone sent no bytes for this device.</p>}</>}
    {V.length > 1 && <><h3>Changes <span>{V[0].of > V.length ? `the newest ${V.length} of ${num(V[0].of)}` : V.length - 1}</span></h3><div style={{margin: '0 -18px'}}>{diff.map(({v, was, of}) => <button key={v.id} className="li" aria-pressed={v.id === pick} onClick={() => setPick(v.id === pick ? null : v.id)}><span className="mono dim">{time(v.at, true)}</span><span>{of.length ? <Changes of={of} /> : was ? 'Other bytes, same fields' : V[0].of > V.length ? 'Older changes are not listed' : 'First broadcast heard'}</span></button>)}</div></>}</div>;
}
export default function Bluetooth() {
  const s = useShell(), q = useData(`/ble${qs({device: s.device})}`), d = q.data, [sel, setSel] = useState<string | null>(null), [show, setShow] = useState('all'), [find, setFind] = useState('');
  // While a scan runs the page is live by itself, so the stored day is asked for only now and then.
  const now = useRef({reload: q.reload, live: false}), due = useRef<any>(0);
  const scan = useScan('ble', 'ble.seen', s.device, () => { due.current ||= setTimeout(() => { due.current = 0; now.current.reload(); }, now.current.live ? 10_000 : 0); }), spot = scan?.place;
  now.current = {reload: q.reload, live: !!scan};
  useEffect(() => () => clearTimeout(due.current), []);
  const N: any[] = useMemo(() => {
    const live = new Map<string, any>((Array.isArray(scan?.body.devices) ? scan.body.devices : []).filter((x: any) => x?.address).map((x: any) => [String(x.address).toUpperCase(), x])), have: any[] = d?.devices ?? [], had = new Set(have.map(x => x.address));
    const fresh = [...live].filter(([a]) => !had.has(a)).map(([address, x]) => ({...x, address, best: x.dbm, n: 0, first: scan.at, last: scan.at, place: spot && {lat: spot.lat, lon: spot.lon, off: spot.rounded_m ?? 0, places: 1, rounded: !!spot.rounded_m}}));
    return [...fresh, ...have].map(x => { const l = live.get(x.address); return {...x, ...(l && {name: l.name || x.name, tag: l.tag || x.tag, last: scan.at, best: Math.max(x.best ?? -999, l.dbm ?? -999)}), id: x.address, rec: x.id, live: l, now: l?.dbm, lat: x.place?.lat ?? null, lon: x.place?.lon ?? null, places: x.place?.places ?? 0, off: x.place?.off ?? 0, rounded: !!x.place?.rounded}; })
      .map(x => ({...x, near: metres(x)}));
  }, [d, scan]); // eslint-disable-line
  const some = N.filter(x => show === 'all' || (show === 'own' ? x.own : x.tag)), {out: at, groups} = useMemo(() => lay(some), [N, show]), a = at.find(x => x.address === sel) ?? N.find(x => x.address === sel); // eslint-disable-line
  const draw = (m: Map_) => {
    const ink = css('--ink'), bg = css('--bg'), is = ['==', ['get', 'sel'], 1], tag = ['==', ['get', 'k'], 2], other = ['==', ['get', 'k'], 0];
    src(m, 'dv', fc(at.map(x => pt(x.p, {id: x.address, n: nameOf(x), k: x.tag ? 2 : x.own ? 1 : 0, sel: x.address === sel ? 1 : 0}))));
    src(m, 'rnd', fc(a?.p ? [ln(ring(a.placed ? a.p : a.from, a.r / 1000))] : []));
    src(m, 'here', fc(groups.map(g => pt(g.at))));
    add(m, {id: 'here', type: 'circle', source: 'here', paint: {'circle-radius': 5, 'circle-color': css('--ok'), 'circle-stroke-color': bg, 'circle-stroke-width': 2}});
    add(m, {id: 'rnd', type: 'line', source: 'rnd', paint: {'line-color': ink, 'line-width': 1.2, 'line-dasharray': [2, 3]}});
    add(m, {id: 'dv', type: 'circle', source: 'dv', paint: {'circle-radius': ['case', is, 9, 6], 'circle-color': ['case', is, css('--read'), tag, css('--leak'), other, bg, ink], 'circle-stroke-color': ['case', is, bg, other, ink, bg], 'circle-stroke-width': 2}});
    add(m, {id: 'dvl', type: 'symbol', source: 'dv', minzoom: 11, layout: {'text-field': ['get', 'n'], 'text-font': font, 'text-size': 12.5, 'text-offset': [0, .9], 'text-anchor': 'top'}, paint: {'text-color': ink, 'text-halo-color': bg, 'text-halo-width': 2}});
  };
  const L = some.filter(x => !find || `${nameOf(x)} ${x.type} ${x.company} ${x.address}`.toLowerCase().includes(find.toLowerCase())).sort((x, y) => +!!y.live - +!!x.live || (x.live ? (y.best ?? -999) - (x.best ?? -999) : +new Date(y.last) - +new Date(x.last))), heard = L.filter(x => x.live).length;
  return <><Head title="Bluetooth" sub={<>{d && `${plural(Math.max(d.total, N.length), 'device')}. `}Deleted 1 day after they were heard.{scan && ` Live: ${N.filter(x => x.live).length} heard now.`}</>} /><State of={q} /><div className="split"><div className="mn"><MapView draw={draw} layers={['dv']} pick={id => setSel(id)} at={at.map(x => x.p)} close={19} goZoom={17} go={a?.p ?? null}>
    <div className="hud bl"><div className="key"><span><Dot /> yours</span><span><Dot open /> other devices</span><span><Dot c="var(--leak)" /> trackers</span><span><Dot c="var(--ok)" /> where you heard them</span></div>{groups.length > 0 && <div className="key" style={{marginTop: 6, maxWidth: 420}}>From fewer than three spots only a rough distance is known, not the direction, so those are spread around the spot.</div>}</div></MapView></div>
    <div className="pan">{a ? <Device key={a.address} x={{...a, id: a.rec}} back={() => setSel(null)} /> : <><div className="pad" style={{paddingBottom: 10}}><Chips items={[['all', 'All', N.length], ['own', 'Yours', N.filter(x => x.own).length], ['tags', 'Trackers', N.filter(x => x.tag).length]]} on={show} set={setShow} /><input className="fd" style={{marginTop: 10}} placeholder="Name, maker or hardware address" aria-label="Find a device" value={find} onChange={e => setFind(e.target.value)} /></div>
      {L.slice(0, 400).map((x, i) => <div key={x.address}>{heard > 0 && (i === 0 || i === heard) && <div className="pad h3" style={{margin: 0, paddingBottom: 6}}>{i ? 'Earlier' : 'Heard now'}</div>}<button className="li" onClick={() => setSel(x.address)}><Icon n={icon(x)} c={x.tag ? 'c-leak' : ''} /><span><b className="brk">{nameOf(x)}</b><small>{[x.own && 'Yours', x.name && x.tag, (x.name || x.tag) && x.type, x.name && x.company].filter(Boolean).join(', ') || x.address}</small><small>{time(x.first)} to {x.live ? 'now' : time(x.last)}</small></span><span className="mono dim" style={{textAlign: 'right'}}>{x.now ?? x.dbm ?? '?'} dBm<small>~{x.near} m</small></span></button></div>)}
      {L.length > 400 && <div className="pad dim">{num(L.length - 400)} more. Search to find them.</div>}{L.length > 0 && <div className="pad dim">Many devices change their address every few minutes and then count as new.</div>}
      {d && !L.length && <Empty title={N.length ? 'None of these' : 'No devices in the last day'}>{N.length ? 'Nothing heard today fits this filter.' : 'Run Bluetooth in the app, and turn on sending it to this server.'}</Empty>}</>}</div></div></>;
}
