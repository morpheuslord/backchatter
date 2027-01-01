'use client';
import {useEffect, useMemo, useRef, useState} from 'react';
import {qs, useData, useScan} from '@/lib/api';
import {ago, clamp, dir, num, stamp, time, when} from '@/lib/format';
import {add, css, cut, fc, font, ln, pt, ring, src, type Map_} from '@/lib/map';
import {Chips, Empty, Head, Icon, KV, State, Tabs} from '@/components/ui';
import {MapView} from '@/components/map';
import {RecordPanel} from '@/components/record';
import {Track} from '@/components/track';
import {useRef_, useShell} from '@/components/shell';

const WHO: Record<string, [string, string]> = {GPS: ['US Space Force', 'Global navigation'], GLONASS: ['Roscosmos', 'Global navigation'], Galileo: ['EUSPA', 'Global navigation'], BeiDou: ['China Satellite Navigation Office', 'Global navigation'], QZSS: ['Cabinet Office, Japan', 'Navigation for Asia and Oceania'], SBAS: ['Regional operators', 'Corrections for navigation']};
const key = (x: any) => String(x.norad ?? `${x.system}-${x.svid}`), xy = (az: number, el: number, r = 150) => { const d = (90 - Math.max(el, -8)) / 90 * r, a = az * Math.PI / 180; return [d * Math.sin(a), -d * Math.cos(a)]; };

// Heights of the orbits in km. Some BeiDou, all QZSS and SBAS hang far higher than the rest.
const HIGH = new Set([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 13, 16, 38, 39, 40, 59, 60, 61, 62]), km = (h: any) => (h.system === 'BeiDou' ? (HIGH.has(+h.svid) ? 35786 : 21528) : ({GPS: 20180, GLONASS: 19130, Galileo: 23222} as any)[h.system] ?? 35786);
/** Where a satellite is, from the direction the phone reports and the height of its orbit. For satellites without orbit data. */
function below(h: any, at: any) {
  if (!at || h.az == null || h.el == null) return {};
  const r = Math.PI / 180, e = Math.max(0, h.el) * r, k = km(h), g = Math.PI / 2 - e - Math.asin(6378 * Math.cos(e) / (6378 + k)), a = at.lat * r, z = h.az * r, la = Math.asin(Math.sin(a) * Math.cos(g) + Math.cos(a) * Math.sin(g) * Math.cos(z));
  const lon = at.lon + Math.atan2(Math.sin(z) * Math.sin(g) * Math.cos(a), Math.cos(g) - Math.sin(a) * Math.sin(la)) / r;
  return {lat: la / r, lon: (lon + 540) % 360 - 180, km: k, rough: true};
}
/** Joins what the phone heard with where the orbits put each satellite. */
function join(d: any) {
  // A phone lists a satellite once per frequency it hears. They become one row with the strongest signal.
  const one = new Map<string, any>();
  for (const h of d.heard?.body?.sats ?? []) { const k = `${h.system}-${h.svid}`, was = one.get(k); one.set(k, was ? {...(h.cn0 > was.cn0 ? h : was), used: h.used || was.used} : h); }
  const heard = [...one.values()], fresh = d.heard && Math.abs(+new Date(d.at) - +new Date(d.heard.at)) < 15 * 6e4, used = new Set<any>();
  const S = d.satellites.map((s: any) => { const h = fresh ? heard.find(x => x.system === s.system && String(x.svid) === String(s.prn)) : undefined; if (h) used.add(h); return {...s, h, bad: h && h.cn0 > 0 && s.el != null && s.el < -5}; });
  return [...S, ...(fresh ? heard.filter(h => !used.has(h)).map(h => ({name: `${h.system} ${h.svid}`, system: h.system, prn: h.svid, svid: h.svid, h, az: h.az, el: h.el, ...below(h, d.here)})) : [])].map(s => ({...s, key: key(s)}));
}
function Sky({S, sel, pick}: {S: any[]; sel: string; pick: (k: string) => void}) {
  const up = S.filter(s => s.el != null && (s.el > 0 || s.bad)), taken: number[][] = [];
  const show = [...up].sort((a, b) => +(b.key === sel) - +(a.key === sel)).map(s => { const [x, y] = xy(s.az ?? 0, s.el), label = s.key === sel || s.bad || !taken.some(t => Math.abs(t[0] - x) < 34 && Math.abs(t[1] - y) < 14); if (label) taken.push([x, y]); return {s, x, y, label}; }).reverse();
  return <svg viewBox="-172 -172 344 344" role="img" aria-label="Sky above the phone">{[30, 60].map(e => <g key={e}><circle r={(90 - e) / 90 * 150} fill="none" stroke="var(--line)" /><text x="3" y={-(90 - e) / 90 * 150 - 3}>{e}°</text></g>)}<circle r="150" fill="none" stroke="var(--faint)" /><path d="M0-150V150M-150 0H150" stroke="var(--line)" />{([['N', 0, -158], ['E', 163, 4], ['S', 0, 168], ['W', -163, 4]] as const).map(([l, x, y]) => <text key={l} x={x} y={y} textAnchor="middle">{l}</text>)}
    {show.map(({s, x, y, label}) => { const on = s.key === sel, c = s.h?.cn0; return <g key={s.key} onClick={() => pick(s.key)} style={{cursor: 'pointer'}} data-tip={`${s.name}, ${Math.round(s.el)}° up, ${c ? `${c} dB-Hz` : 'not heard'}`}><circle cx={x} cy={y} r="14" fill="transparent" /><circle cx={x} cy={y} r={on ? 7 : 5} fill={s.bad ? 'var(--stop)' : on ? 'var(--read)' : s.h?.used ? 'var(--ink)' : 'var(--bg)'} stroke={c ? 'var(--ink)' : 'var(--faint)'} strokeWidth={on || s.bad ? 0 : 1.5} />{label && <text className="t" x={x + 8} y={y + 4}>{s.prn ?? s.name.slice(0, 8)}</text>}</g>; })}</svg>;
}
const Bar = ({v, bad}: {v?: number; bad?: boolean}) => <div className="row n"><span className="mono" style={{width: 26}}>{v ? Math.round(v) : ''}</span><span style={{height: 4, width: 70, background: 'var(--p2)'}}><span style={{display: 'block', height: 4, background: bad ? 'var(--stop)' : 'var(--ink)', width: `${clamp((v ?? 0) * 2, 0, 100)}%`}} /></span></div>;

export default function Satellites() {
  const s = useShell(), ref = useRef_(), [min, setMin] = useState(0), [at, setAt] = useState(() => Date.now()), [play, setPlay] = useState(false), [sel, setSel] = useState(''), [sys, setSys] = useState('all'), [globe, setGlobe] = useState(true), [tab, setTab] = useState('sky'), [rec, setRec] = useState<string | null>(null);
  const q = useData(`/satellites${qs({at: new Date(at).toISOString(), device: s.device})}`), live = useScan('sat', 'sat.seen', s.device, q.reload), now = !min && !play ? live : null, d = useMemo(() => (q.data && now ? {...q.data, here: now.place ?? q.data.here, heard: {id: 'live', at: now.at, body: now.body}} : q.data), [q.data, now]), S: any[] = useMemo(() => (d ? join(d) : []), [d]), scrub = useRef<any>(null);
  useEffect(() => { if (ref) setRec(ref); }, [ref]);
  const jump = (m: number) => { setMin(m); clearTimeout(scrub.current); scrub.current = setTimeout(() => setAt(Date.now() + m * 6e4), 120); };
  useEffect(() => { if (min || play) return; const t = setInterval(() => setAt(Date.now()), 30_000); return () => clearInterval(t); }, [min, play]);
  useEffect(() => { if (!play) return; const t = setInterval(() => setMin(m => { const n = m >= 1440 ? -2880 : m + 10; setAt(Date.now() + n * 6e4); return n; }), 700); return () => clearInterval(t); }, [play]);
  const V = S.filter(x => sys === 'all' || x.system === sys).sort((a, b) => +!!b.bad - +!!a.bad || (b.el ?? -99) - (a.el ?? -99)), cur = S.find(x => x.key === sel) ?? V[0], kinds = [...new Set(S.map(x => x.system).filter(Boolean))], heard = S.filter(x => x.h?.cn0 > 0);
  const pass = useData<any[]>(tab === 'pass' && cur?.norad && d?.here ? `/satellites/passes${qs({norad: cur.norad, lat: d.here.lat, lon: d.here.lon, hours: 48})}` : null);
  const draw = (m: Map_) => {
    const ink = css('--ink'), bg = css('--bg'), is = ['==', ['get', 'sel'], 1], st = (n: number) => ['==', ['get', 'st'], n];
    src(m, 'foot', fc(cur?.km ? cut(ring([cur.lon, cur.lat], Math.acos(6378 / (6378 + cur.km)) * 6371)).map(c => ln(c)) : []));
    src(m, 'trk', fc(cur?.path ? cut(cur.path).map(c => ln(c)) : []));
    src(m, 'me', fc(d?.here ? [pt([d.here.lon, d.here.lat])] : []));
    src(m, 'sat', fc(V.filter(x => x.lat != null).map(x => pt([x.lon, x.lat], {id: x.key, n: x.name.replace(/\s*\(.*/, ''), st: x.bad ? 3 : x.h?.used ? 2 : x.h?.cn0 ? 1 : 0, sel: x === cur ? 1 : 0}))));
    add(m, {id: 'foot', type: 'line', source: 'foot', paint: {'line-color': ink, 'line-dasharray': [2, 3]}});
    add(m, {id: 'trk', type: 'line', source: 'trk', paint: {'line-color': css('--read'), 'line-width': 2}});
    add(m, {id: 'me', type: 'circle', source: 'me', paint: {'circle-radius': 4, 'circle-color': css('--ok'), 'circle-stroke-color': bg, 'circle-stroke-width': 2}});
    add(m, {id: 'sat', type: 'circle', source: 'sat', paint: {'circle-radius': ['case', is, 8, ['>', ['get', 'st'], 0], 5, 3.4], 'circle-color': ['case', st(3), css('--stop'), is, css('--read'), st(2), ink, st(1), bg, css('--faint')], 'circle-stroke-color': ['case', st(1), ink, bg], 'circle-stroke-width': 1.5}});
    add(m, {id: 'satl', type: 'symbol', source: 'sat', filter: ['any', ['>', ['get', 'st'], 0], is], layout: {'text-field': ['get', 'n'], 'text-font': font, 'text-size': 12, 'text-offset': [0, 1.1], 'text-anchor': 'top'}, paint: {'text-color': ink, 'text-halo-color': bg, 'text-halo-width': 1.5}});
  };
  const none = d && !d.satellites.length, old = d?.satellites.length && Date.now() - Math.max(...d.satellites.map((x: any) => +new Date(x.epoch))) > 5 * 864e5;
  return <><Head title="Satellites" sub={d && (heard.length ? `${heard.length} heard, ${heard.filter(x => x.h.used).length} used for position` : 'The phone heard none around this time') + (now ? ', live from the phone' : '')}><Tabs items={[['sky', 'In the sky'], ['pass', 'Passes'], ['bad', 'Alerts', d?.alerts.length ?? 0, true]]} on={tab} set={setTab} /></Head><State of={q} />
    <div className="split"><div className="mn"><MapView world globe={globe} draw={draw} layers={['sat']} pick={k => k && (setSel(k), setRec(null))} at={d?.here ? [[d.here.lon, d.here.lat]] : undefined} go={cur?.lat != null ? [cur.lon, clamp(cur.lat, -60, 60)] : null}>
        <div className="hud tl"><Chips items={[['all', 'All', S.length], ...kinds.map(k => [k, k, S.filter(x => x.system === k).length] as any)]} on={sys} set={setSys} /></div><div className="hud bl"><Chips items={[['1', 'Globe'], ['0', 'Flat']]} on={globe ? '1' : '0'} set={k => setGlobe(k === '1')} /></div></MapView>
      {old && !min && <p className="dim" style={{padding: '8px 18px 0'}}>These orbits are from {when(Math.max(...d.satellites.map((x: any) => +new Date(x.epoch))))}, so positions are a little off.{d.fetched?.ok === false && ` The last download failed ${ago(d.fetched.last)}: ${d.fetched.note}. The server tries again by itself.`}</p>}
      <div className="bar"><button className="ib" aria-label={play ? 'Pause' : 'Play'} onClick={() => setPlay(!play)}><Icon n={play ? 'pause' : 'play'} /></button><span className="mono" style={{width: 96, flex: 'none'}}>{when(at)}</span><input type="range" id="scr" min="-2880" max="1440" step="5" value={min} aria-label="Time" onChange={e => jump(+e.target.value)} /><span className="dim" style={{width: 74, flex: 'none', textAlign: 'right', whiteSpace: 'nowrap'}}>{min ? `${Math.abs(min) >= 60 ? (Math.abs(min) / 60).toFixed(1) + ' h' : Math.abs(min) + ' min'} ${min < 0 ? 'ago' : 'ahead'}` : now ? 'Live scan' : 'Now'}</span><button className="link" onClick={() => { setPlay(false); setMin(0); setAt(Date.now()); }}>Now</button></div>
      <div className="scroll wide" style={{flex: '0 0 34%'}}>{tab === 'bad' ? (d?.alerts.length ? d.alerts.map((a: any) => <button key={a.id} className="li" aria-pressed={rec === a.id} onClick={() => { setRec(a.id); jump(Math.round((+new Date(a.at) - Date.now()) / 6e4)); }}><Icon n="triangle-alert" c="c-stop" /><span><b>{a.body.title}</b><small>{a.body.detail}</small></span><span className="mono dim">{when(a.at)}</span></button>) : <Empty title="No false signals">The phone reports a signal here when it can’t come from where the satellite is.</Empty>)
        : tab === 'pass' ? (!d?.here ? <Empty title="No place to count from">Passes need one record with a place.</Empty> : <table><thead><tr><th>{cur?.name}</th><th>Highest</th><th className="opt">Path</th><th className="r">Lasts</th></tr></thead><tbody>{pass.data?.map((p, i) => <tr key={i}><td className="mono">{when(p.rise)}</td><td className="mono">{Math.round(p.el)}° at {time(p.top)}</td><td className="opt">from {dir(p.rise_az)}</td><td className="r mono">{Math.round((+new Date(p.set) - +new Date(p.rise)) / 6e4)} min</td></tr>)}{pass.data && !pass.data.length && <tr><td colSpan={4} className="dim">It doesn’t rise above 10° in the next 48 hours.</td></tr>}</tbody></table>)
        : none && !V.length ? <Empty title="No orbit data yet">{d.fetched?.note ? `The last download failed ${ago(d.fetched.last)}: ${d.fetched.note}. The server tries again by itself.` : 'The server is downloading it from CelesTrak.'} Start a satellite scan on the phone, and what it hears shows here within seconds.</Empty>
        : <table><thead><tr><th>Satellite</th><th>Signal</th><th className="r">Height</th><th className="opt">Direction</th><th>State</th></tr></thead><tbody>{V.map(x => <tr key={x.key} data-k="" aria-selected={x === cur} onClick={() => { setSel(x.key); setRec(null); }}><td><button className="link" style={{color: 'inherit'}}>{x.name}</button></td><td><Bar v={x.h?.cn0} bad={x.bad} /></td><td className="r mono">{x.el != null && `${Math.round(x.el)}°`}</td><td className="opt">{x.az != null && dir(x.az)}</td><td>{x.bad ? <span className="c-stop">Below the horizon</span> : x.h?.cn0 ? <>{x.h.used ? 'Used' : 'Heard'}<small className="mono">{time(d.heard.at, true)}</small></> : <span className="dim">{x.el > 10 ? 'Overhead' : 'Out of sight'}</span>}</td></tr>)}</tbody></table>}</div></div>
      <div className="pan">{rec ? <RecordPanel id={rec} back={() => setRec(null)} /> : cur ? <><div style={{padding: '10px 18px 0'}}><Sky S={V} sel={cur.key} pick={setSel} /></div><div className="pad"><h2>{cur.name}</h2><p className="dim">{WHO[cur.system] ? `${WHO[cur.system][1]}, run by ${WHO[cur.system][0]}` : 'Other satellite'}</p>{cur.bad && <div className="warn"><b className="c-stop"><Icon n="triangle-alert" /> This signal can’t be from {cur.name}</b>The phone heard {Math.round(cur.h.cn0)} dB-Hz, but the orbit puts it {Math.abs(Math.round(cur.el))}° below the horizon.</div>}
        <h3>Position <span>{cur.rough ? 'worked out from its direction' : when(at)}</span></h3><KV of={{Above: cur.lat != null && <span className="mono">{Math.abs(cur.lat).toFixed(1)}° {cur.lat < 0 ? 'S' : 'N'}, {Math.abs(cur.lon).toFixed(1)}° {cur.lon < 0 ? 'W' : 'E'}</span>, Height: cur.km && `${num(Math.round(cur.km))} km`, 'From the phone': cur.el == null ? 'No place known' : cur.el > 0 ? `${Math.round(cur.el)}° up, towards ${dir(cur.az)}` : `Below the horizon (${Math.round(cur.el)}°)`}} />
        <h3>Operation</h3><KV of={{Orbit: cur.minutes && `Every ${cur.minutes > 120 ? (cur.minutes / 60).toFixed(1) + ' h' : Math.round(cur.minutes) + ' min'}`, 'Catalogue no.': cur.norad && <span className="mono">{cur.norad}</span>, Number: cur.prn && `${cur.system ?? ''} ${cur.prn}`, 'Heard now': cur.h?.cn0 ? `${Math.round(cur.h.cn0)} dB-Hz${cur.h.used ? ', used for position' : ''}, ${stamp(d.heard.at)}` : 'No', 'Orbit data from': cur.epoch && when(cur.epoch)}} />{/^\d+$/.test(cur.prn ?? '') && <Track what="sat" id={`${cur.system}-${+cur.prn}`} />}</div></> : d && <div className="pad dim">Nothing to show for this moment.</div>}</div></div></>;
}
