'use client';
import {useEffect, useMemo, useRef, useState, type KeyboardEvent, type PointerEvent} from 'react';
import {qs, useData, useLive, useScan} from '@/lib/api';
import {appName, clamp, date, dir, num, period, plural, size, span, stamp, time} from '@/lib/format';
import {Chips, KV, State} from './ui';
import {useShell} from './shell';

type What = 'sat' | 'cell' | 'wifi' | 'flow' | 'server';
type Point = {id?: string; at: number; device: string; v: number | null; spell?: number; live?: number; [k: string]: any};
const SCAN: Record<string, [string, string]> = {sat: ['sat', 'sat.seen'], cell: ['cell', 'tower.seen'], wifi: ['wifi', 'wifi.seen']};
const TITLE: Record<What, string> = {sat: 'Signal over time', cell: 'Signal over time', wifi: 'Signal over time', flow: 'This app and this server over time', server: 'Connections over time'};
const LONG: Record<string, [string, number]> = {m: ['10 minutes', 6e5], h: ['hour', 36e5], d: ['day', 864e5]};
const S = 1e3, MIN = 6e4, H = 36e5, D = 864e5, STEPS = [1, 2, 5, 10, 15, 30].map(x => x * S).concat([1, 2, 5, 10, 15, 30].map(x => x * MIN), [1, 2, 3, 6, 12].map(x => x * H), [1, 2, 7, 14, 30, 91, 182, 365, 730, 1825, 3650].map(x => x * D));
const DASH = [undefined, '5 3', '1.5 3', '8 3 2 3'], W = 344, L = 42, R = 337, TOP = 8, LOW = 104;

/** What one line of a running scan says about this thing, as a point. The names are the ones the pages use. */
function heard(what: What, id: string, m: any): Point | null {
  const list: any[] = (what === 'sat' ? m.body.sats : what === 'cell' ? m.body.cells : m.body.networks) ?? [], base = {at: +m.at, device: m.device, live: Date.now(), ...m.place};
  if (!Array.isArray(list)) return null;
  if (what === 'sat') {
    const of = list.filter(x => `${x.system}-${x.svid}` === id && x.cn0 > 0).sort((a, b) => b.cn0 - a.cn0);
    return of.length ? {...base, v: of[0].cn0, el: of[0].el, az: of[0].az, used: of.some(x => x.used), all: of.map(x => x.cn0)} : null;
  }
  const x = list.find(x => (what === 'wifi' ? x.bssid : [x.mcc, x.mnc, x.tac, x.cid].filter(y => y != null).join('-')) === id);
  return x && typeof x.dbm === 'number' ? {...base, v: x.dbm, channel: x.channel, radio: x.radio} : null;
}
const fromFlow = (r: any, device: string): Point => { const {out, in: in_, ms} = r.body; return {id: r.id, at: +r.at, device, live: Date.now(), v: out == null && in_ == null ? null : Number(out ?? 0) + Number(in_ ?? 0), app: r.app, out, in: in_, ms}; };

function ticks(a: number, b: number) {
  const step = STEPS.find(s => (b - a) / s <= 4.5) ?? 3650 * D, off = new Date(a).getTimezoneOffset() * MIN, out: number[] = [];
  for (let t = Math.ceil((a - off) / step) * step + off; t <= b; t += step) out.push(t);
  return {at: out, label: (t: number) => (step >= D ? date(t, step > 200 * D ? {month: 'short', year: 'numeric'} : undefined) : time(t, step < MIN))};
}
/** The history of one satellite, tower, network or connection. `like` is the connection's own record, to know its next ones. */
export const Track = (p: {what: What; id: string; like?: any}) => { const s = useShell(); return <One key={`${p.what} ${p.id} ${s.device}`} {...p} />; };

function One({what, id, like}: {what: What; id: string; like?: any}) {
  const s = useShell(), flows = what === 'flow' || what === 'server', [range, setRange] = useState('all'), [end, setEnd] = useState(() => Date.now()), [live, setLive] = useState<Point[]>([]), [pick, setPick] = useState<Point | null>(null), [open, setOpen] = useState(false);
  const back = LONG[range]?.[1], q = useData(`/track/${what}/${encodeURIComponent(id)}${qs({device: s.device, from: back && new Date(end - back).toISOString()})}`), d = q.data, due = useRef<any>(0), chosen = useRef(false), again = useRef(() => {});
  again.current = () => (back ? setEnd(Date.now()) : q.reload());
  const soon = () => { due.current ||= setTimeout(() => { due.current = 0; again.current(); }, 2500); };
  const scan = useScan(SCAN[what]?.[0] ?? '', SCAN[what]?.[1] ?? '', s.device, soon);
  useEffect(() => () => clearTimeout(due.current), []);
  useEffect(() => { if (!back) return; const t = setInterval(() => setEnd(Date.now()), 30_000); return () => clearInterval(t); }, [back]);
  useEffect(() => {
    const p = scan && !flows && heard(what, id, scan);
    if (!p) return;
    setLive(l => (l.some(x => x.at === p.at && x.device === p.device) ? l : [...l, p].slice(-3600)));
    if (!chosen.current) { chosen.current = true; setRange('m'); }  // what happens now is what one looks for while a scan runs
  }, [scan]); // eslint-disable-line
  useLive(m => {
    if (!flows || m.type !== 'records' || (s.device && m.device !== s.device)) return;
    const mine = m.records.filter((r: any) => r.kind === 'flow' && (what === 'server' ? r.host === id.toLowerCase() : r.app === like?.app && (like?.host ? r.host === like.host : !r.host && r.body.ip === like?.body?.ip)));
    if (mine.length) { setLive(l => [...l, ...mine.map((r: any) => fromFlow(r, m.device))].slice(-1000)); soon(); }
  });
  const kept: Point[] = useMemo(() => (d?.points ?? []).map((p: any) => ({...p, at: +new Date(p.at)})), [d]);
  useEffect(() => {  // stored records take the place of the live ones
    if (!d) return;
    const now = Date.now(), ids = new Set(kept.map(p => p.id)), last = new Map<string, number>();
    for (const p of kept) last.set(p.device, Math.max(p.at, last.get(p.device) ?? 0));
    setLive(l => l.filter(p => (flows ? !ids.has(p.id) && now - p.live! < 2000 : p.at > (last.get(p.device) ?? 0))));
  }, [kept]); // eslint-disable-line
  if (!d) return <><h3>{TITLE[what]}</h3><div style={{position: 'relative', minHeight: 24}}><State of={q} /></div></>;

  const now = Math.max(end, live.at(-1)?.at ?? 0), from = back ? now - back : 0, ids = new Set(kept.map(p => p.id)), fresh = live.filter(p => p.at >= from && !(p.id && ids.has(p.id)));
  const P = [...kept.filter(p => p.at >= from), ...fresh].sort((a, b) => a.at - b.at), phones = [...new Set(P.map(p => p.device))], first = Math.min(d.first ? +new Date(d.first) : Infinity, live[0]?.at ?? Infinity), last = Math.max(d.last ? +new Date(d.last) : 0, ...live.slice(-50).map(p => p.at));
  const unit = flows ? 'bytes' : d.unit, said = (v: number | null) => (v == null ? 'size not sent' : flows ? size(v) : `${Math.round(v * 10) / 10} ${unit}`), verb = flows ? 'contacted' : 'heard';
  const more = (p: Point) => [p.el != null && `${Math.round(p.el)}° up`, p.az != null && `${Math.round(p.az)}° ${dir(p.az)}`, p.used && 'used for position', p.all?.length > 1 && `${p.all.map((x: number) => Math.round(x)).join(' and ')} on ${p.all.length} frequencies`, p.radio, p.channel != null && `channel ${p.channel}`, what === 'server' && appName(p.app), p.out != null && `${size(p.out)} sent`, p.in != null && `${size(p.in)} received`, p.ms != null && `${num(p.ms)} ms`].filter(Boolean).join(', ');
  const place = (p: Point) => p.lat != null && `${p.lat.toFixed(p.rounded_m ? 2 : 4)}, ${p.lon.toFixed(p.rounded_m ? 2 : 4)}${p.rounded_m ? ', rounded' : ''}`;
  const head = <h3>{TITLE[what]} <span>{scan && fresh.length > 0 ? <span className="tag">live</span> : flows ? 'sent and received' : unit}</span></h3>;
  if (!d.readings && !live.length) return <>{head}<p className="dim">{flows ? 'No connection is stored for this yet.' : what === 'sat' ? 'No phone has sent a reading of this satellite yet.' : 'No reading is stored for this yet.'}</p></>;

  // The frame
  const a0 = back ? from : first, b0 = back ? now : last, pad = Math.max(0, (S * 20 - (b0 - a0)) / 2), a = a0 - pad, b = b0 + pad, X = (t: number) => L + clamp((t - a) / (b - a), 0, 1) * (R - L), T = ticks(a, b), V = P.filter(p => p.v != null && (!flows || p.v > 0)).map(p => p.v as number);
  let lo = Math.min(...V), hi = Math.max(...V);
  if (flows) { lo = V.length ? Math.floor(Math.log10(lo)) : 0; hi = V.length ? Math.max(lo + 1, Math.ceil(Math.log10(hi))) : 1; }
  else { lo = Math.floor((lo - 2) / 10) * 10; hi = Math.ceil((hi + 2) / 10) * 10; }
  const Y = (v: number | null) => (v == null || (flows && v <= 0) ? LOW : LOW - 4 - ((flows ? Math.log10(v) : v) - lo) / (hi - lo) * (LOW - 4 - TOP)), rows = Math.ceil((hi - lo) / (flows ? 3 : 40)) * (flows ? 1 : 10), marks: number[] = [];
  for (let v = lo; v <= hi; v += rows) marks.push(v);
  const line = (l: Point[], cut: (p: Point, was: Point) => boolean) => l.map((p, i) => `${i && !cut(p, l[i - 1]) ? 'L' : 'M'}${X(p.at).toFixed(1)} ${Y(p.v).toFixed(1)}h.01`).join('');
  const on = pick && P.length ? P.reduce((x, p) => (Math.abs(p.at - pick.at) + +(p.device !== pick.device) < Math.abs(x.at - pick.at) + +(x.device !== pick.device) ? p : x)) : null, show = on ?? P.at(-1), at = show ? P.indexOf(show) : 0;
  const fresher = flows ? 'just arrived' : scan ? 'live' : 'not stored yet';
  const text = (p: Point) => [stamp(p.at), said(p.v), p.live && fresher, more(p), phones.length > 1 && s.name(p.device), place(p)].filter(Boolean).join(', ');
  const point = (e: PointerEvent<SVGSVGElement>) => {
    if (!P.length) return;
    const r = e.currentTarget.getBoundingClientRect(), x = (e.clientX - r.left) / r.width * W, y = (e.clientY - r.top) / r.height * 128;
    setPick(P.reduce((z, p) => { const m = Math.abs(X(p.at) - x) * 4 + Math.abs(Y(p.v) - y), n = Math.abs(X(z.at) - x) * 4 + Math.abs(Y(z.v) - y); return m < n ? p : z; }));
  };
  const key = (e: KeyboardEvent) => {
    const to = ({ArrowLeft: at - 1, ArrowDown: at - 1, ArrowRight: at + 1, ArrowUp: at + 1, PageUp: at + 10, PageDown: at - 10, Home: 0, End: P.length - 1} as any)[e.key];
    if (e.key === 'Escape') setPick(null);
    if (to == null || !P.length) return;
    e.preventDefault(); setPick(P[clamp(to, 0, P.length - 1)]);
  };
  const spells: any[] = d.spells, groups = flows ? spells.filter(x => x.n > 1) : spells, single = new Set(spells.filter(x => x.n === 1).map(x => `${x.device} ${x.spell}`));
  return <>{head}<Chips items={[['m', '10 min'], ['h', 'Hour'], ['d', 'Day'], ['all', 'All']]} on={range} set={k => { chosen.current = true; setPick(null); setEnd(Date.now()); setRange(k); }} />
    {!P.length ? <p className="dim" style={{marginTop: 10}}>{q.busy ? 'Loading.' : `Not ${verb} in the last ${LONG[range]?.[0] ?? 'while'}. Last time was ${stamp(last)}.`}</p> : <>
      <svg viewBox={`0 0 ${W} 128`} style={{marginTop: 10, touchAction: 'pan-y', cursor: 'crosshair'}} tabIndex={0} role="slider" aria-label={`${TITLE[what]}. Arrow keys go from reading to reading`} aria-valuemin={1} aria-valuemax={P.length} aria-valuenow={at + 1} aria-valuetext={show && text(show)}
        onPointerMove={point} onPointerDown={point} onPointerLeave={e => { if (e.pointerType === 'mouse' && document.activeElement !== e.currentTarget) setPick(null); }} onKeyDown={key} onFocus={() => setPick(x => x ?? P.at(-1)!)} onBlur={() => setPick(null)}>
        <rect width={W} height="128" fill="transparent" />
        {marks.map(v => <g key={v}><path d={`M${L} ${Y(flows ? 10 ** v : v)}H${R}`} stroke="var(--line)" /><text x={L - 6} y={Y(flows ? 10 ** v : v) + 4} textAnchor="end">{flows ? size(10 ** v).replace('.0', '') : v}</text></g>)}
        {T.at.map(t => <g key={t}><path d={`M${X(t)} ${LOW + 7}v3`} stroke="var(--faint)" /><text x={clamp(X(t), 26, W - 26)} y="125" textAnchor="middle">{T.label(t)}</text></g>)}
        {spells.map(x => { const f = +new Date(x.from), t = +new Date(x.to); return t < a ? null : <rect key={`${x.device} ${x.spell}`} x={X(f)} y={LOW + 2} width={Math.max(1.5, X(t) - X(f))} height="4" fill="var(--ink)" opacity={phones.length > 1 ? .5 : 1} />; })}
        {d.spells_total > spells.length && kept.filter(p => p.at >= a && p.at < +new Date(spells.at(-1).from)).map(p => <rect key={p.id} x={X(p.at)} y={LOW + 2} width="1.5" height="4" fill="var(--ink)" />)}
        {flows ? P.map((p, i) => <path key={p.id ?? i} d={`M${X(p.at).toFixed(1)} ${LOW}V${Math.min(LOW - 3, Y(p.v)).toFixed(1)}`} stroke={p.live ? 'var(--faint)' : 'var(--ink)'} strokeWidth={P.length > 150 ? 1 : 2} />)
          : phones.map((ph, i) => { const own = kept.filter(p => p.device === ph && p.at >= from), now = fresh.filter(p => p.device === ph), join = own.at(-1); return <g key={ph} fill="none" strokeWidth="1.6" strokeLinecap="round" strokeLinejoin="round">
            <path d={line(own, (p, was) => p.spell !== was.spell)} stroke="var(--ink)" strokeDasharray={DASH[i % DASH.length]} />
            {now.length > 0 && <path d={line([...(join && now[0].at - join.at < d.gap_s * S ? [join] : []), ...now], (p, was) => !!was.live && p.at - was.at > 15 * S)} stroke="var(--faint)" />}
            {own.filter(p => own.length <= 40 || single.has(`${ph} ${p.spell}`)).map(p => <circle key={p.id} cx={X(p.at)} cy={Y(p.v)} r="2.2" fill="var(--ink)" />)}</g>; })}
        {on ? <><path d={`M${X(on.at)} ${TOP}V${LOW}`} stroke="var(--read)" /><circle cx={X(on.at)} cy={Y(on.v)} r="4.5" fill="var(--read)" stroke="var(--bg)" strokeWidth="1.5" /></> : show?.live && <circle cx={X(show.at)} cy={Y(show.v)} r="4.5" fill="var(--bg)" stroke="var(--ink)" strokeWidth="2" />}</svg>
      {show && <div style={{minHeight: 58, fontSize: 13, marginTop: 4}}><b className="mono" style={{marginRight: 10}}>{stamp(show.at)}</b><b>{said(show.v)}</b>{show.live && <> <span className="tag">{fresher}</span></>}<div className="dim">{[more(show), phones.length > 1 && s.name(show.device), place(show)].filter(Boolean).join(', ')}</div></div>}
      {phones.length > 1 && !flows && <div className="dim row" style={{fontSize: 12.5}}>{phones.map((p, i) => <span key={p} className="row n" style={{gap: 5}}><svg width="22" height="6" aria-hidden="true"><path d="M0 3H22" stroke="var(--ink)" strokeWidth="1.6" strokeDasharray={DASH[i % DASH.length]} /></svg>{s.name(p)}</span>)}</div>}</>}
    {q.error && <p className="c-stop">{q.error}</p>}
    <KV of={{[`First ${verb}`]: <span className="mono">{stamp(first)}</span>, [`Last ${verb}`]: <span className="mono">{stamp(last)}</span>, [flows ? 'Connections' : 'Stored readings']: `${num(d.between)}${d.between !== d.readings ? ` of ${num(d.readings)}` : ''}${d.spells_total > 1 && d.spells_total < d.between ? `, in ${num(d.spells_total)} periods` : ''}`}} />
    {d.thinned && <p className="dim" style={{fontSize: 12.5, marginTop: 4}}>Drawn from {num(kept.length)} of them: the lowest and highest of each stretch.</p>}
    {P.length > 0 && <button className="link" style={{marginLeft: -4}} aria-expanded={open} onClick={() => setOpen(!open)}>{open ? 'Hide the table' : 'Show as a table'}</button>}
    {open && P.length > 0 && <div style={{maxHeight: 320, overflow: 'auto', margin: '0 -18px', borderTop: '1px solid var(--line)'}} tabIndex={0} role="region" aria-label="Periods and readings">
      {groups.length > 0 && <table><thead><tr><th>{flows ? 'Period' : 'Period heard'}</th><th className="r">Lowest to highest</th></tr></thead><tbody>{groups.slice(0, 50).map(x => <tr key={`${x.device} ${x.spell}`}><td className="mono">{x.n > 1 ? period(x.from, x.to) : stamp(x.from)}<small>{x.n > 1 ? `${span((+new Date(x.to) - +new Date(x.from)) / S)}, ${plural(x.n, flows ? 'connection' : 'reading')}` : 'One reading'}{phones.length > 1 && `, ${s.name(x.device)}`}</small></td><td className="r mono">{x.low == null ? '' : x.low === x.high ? said(x.low) : `${flows ? size(x.low) : Math.round(x.low * 10) / 10} to ${said(x.high)}`}</td></tr>)}{(groups.length > 50 || d.spells_total > spells.length) && <tr><td colSpan={2} className="dim">Earlier periods are not listed. Choose a shorter time to see them.</td></tr>}</tbody></table>}
      <table><thead><tr><th>{flows ? 'Connection' : 'Reading'}</th><th className="r">{flows ? 'Size' : 'Signal'}</th></tr></thead><tbody>{[...P].reverse().slice(0, 700).map((p, i) => <tr key={p.id ?? `${p.at} ${p.device} ${i}`}><td><time className="mono" dateTime={new Date(p.at).toISOString()}>{stamp(p.at)}</time><small>{[p.live && fresher, more(p), phones.length > 1 && s.name(p.device), place(p)].filter(Boolean).join(', ')}</small></td><td className="r mono">{said(p.v)}</td></tr>)}</tbody></table></div>}</>;
}
