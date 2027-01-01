'use client';
import {useEffect, useMemo, useState} from 'react';
import {qs, useData, useScan} from '@/lib/api';
import {DAY, num, period, stamp, when} from '@/lib/format';
import {basis, far} from '@/lib/lay';
import {add, css, fc, font, ln, pt, ring, src, type Map_} from '@/lib/map';
import {drawSpots, useSpots} from '@/lib/spots';
import {AddTo, Chips, Empty, Head, Icon, KV, State, To} from '@/components/ui';
import {Dot, MapView} from '@/components/map';
import {RecordPanel} from '@/components/record';
import {Track} from '@/components/track';
import {useRef_, useShell} from '@/components/shell';

const B = 12;
const Hist = ({v}: {v: number[]}) => { const b = Array(B).fill(0); v.forEach(d => b[Math.min(B - 1, Math.max(0, Math.floor((d + 120) / 5)))]++); const M = Math.max(...b, 1);
  return <svg viewBox="0 0 344 96" role="img" aria-label="Signal readings">{b.map((n, i) => <rect key={i} x={i * 28.6 + 1} y={74 - n / M * 66} width="26.6" height={n / M * 66} fill="var(--ink)" data-tip={`${-120 + i * 5} to ${-115 + i * 5} dBm: ${n} readings`} />)}<path d="M0 74.5H344" stroke="var(--line)" /><text x="0" y="90">−120 weak</text><text x="344" y="90" textAnchor="end">−60 dBm strong</text></svg>; };

export default function Towers() {
  const s = useShell(), ref = useRef_(), [days, setDays] = useState(90), [sel, setSel] = useState<string | null>(null), [rec, setRec] = useState<string | null>(null), [L, setL] = useState(new Set(['towers', 'signal'])), [find, setFind] = useState('');
  const since = useMemo(() => new Date(Math.floor(Date.now() / 36e5) * 36e5 - days * DAY).toISOString(), [days]), q = useData(`/towers${qs({device: s.device, since})}`), d = q.data;
  useEffect(() => { if (ref) /^[0-9a-f]{8}-[0-9a-f]{4}-/.test(ref) ? setRec(ref) : setSel(ref); }, [ref]);
  const scan = useScan('cell', 'tower.seen', s.device, q.reload), heard = new Map<string, any>((scan?.body.cells ?? []).map((c: any) => [[c.mcc, c.mnc, c.tac, c.cid].filter(x => x != null).join('-'), c]));
  const known: any[] = (d?.cells ?? []).map((c: any) => ({...c, rec: c.id, lat: c.place?.lat, lon: c.place?.lon})), had = new Set(known.map(c => c.cell));
  const cells: any[] = [...[...heard].filter(([k]) => !had.has(k)).map(([cell, c]) => ({...c, cell, n: 1, best: c.dbm, mean: c.dbm, first: scan.at, last: scan.at})), ...known].map(c => ({...c, now: heard.get(c.cell)?.dbm})).sort((a, b) => (b.now ?? -999) - (a.now ?? -999)), t = cells.find(c => c.cell === sel), al: any[] = d?.alerts ?? [], placed = cells.filter(c => c.lat != null), said = cells.filter(c => c.known), reads: any[] = d?.readings ?? [], mine = t ? reads.filter(r => r.cell === t.cell) : [];
  const spots = useSpots('tower', t?.rec, sel, s.device, d), ta = spots?.rings[0], by = (c: any) => c.known.from || 'The tower itself';
  const draw = (m: Map_) => {
    const ink = css('--ink'), bg = css('--bg');
    src(m, 'rd', fc(L.has('signal') ? reads.filter(r => r.cell !== t?.cell).map(r => pt([r.lon, r.lat], {s: r.dbm, on: t ? 0 : 1})) : []));
    src(m, 'lnk', fc(t?.lat != null ? (spots?.spots ?? []).slice(0, 200).map(r => ln([[t.lon, t.lat], [r.lon, r.lat]])) : []));
    src(m, 'tw', fc(L.has('towers') ? placed.map(c => pt([c.lon, c.lat], {id: c.cell, n: String(c.cid), s: c.n, sel: c.cell === sel ? 1 : 0})) : []));
    src(m, 'said', fc(L.has('towers') ? said.map(c => pt([c.known.lon, c.known.lat], {id: c.cell, n: `${c.cid}, ${by(c)}`})) : []));
    src(m, 'rnd', fc(t ? [t.lat != null && ring([t.lon, t.lat], t.place.off / 1000), t.known?.off > 0 && ring([t.known.lon, t.known.lat], t.known.off / 1000)].filter(Boolean).map((x: any) => ln(x)) : []));
    src(m, 'al', fc(al.filter(a => a.lat != null).map(a => pt([a.lon, a.lat], {id: a.id}))));
    const is = ['==', ['get', 'sel'], 1];
    add(m, {id: 'rd', type: 'circle', source: 'rd', paint: {'circle-radius': ['interpolate', ['linear'], ['get', 's'], -115, 2, -65, 6], 'circle-color': ['case', ['==', ['get', 'on'], 1], css('--dim'), css('--p3')], 'circle-opacity': ['interpolate', ['linear'], ['get', 's'], -115, .25, -75, .75]}});
    drawSpots(m, spots);
    add(m, {id: 'lnk', type: 'line', source: 'lnk', paint: {'line-color': css('--read'), 'line-opacity': .6}});
    add(m, {id: 'rnd', type: 'line', source: 'rnd', paint: {'line-color': ink, 'line-width': 1.2, 'line-dasharray': [2, 3]}});
    add(m, {id: 'said', type: 'circle', source: 'said', paint: {'circle-radius': 7, 'circle-color': ink, 'circle-stroke-color': bg, 'circle-stroke-width': 2}});
    add(m, {id: 'saidl', type: 'symbol', source: 'said', minzoom: 12, layout: {'text-field': ['get', 'n'], 'text-font': font, 'text-size': 12, 'text-offset': [0, 1.1], 'text-anchor': 'top'}, paint: {'text-color': ink, 'text-halo-color': bg, 'text-halo-width': 2}});
    add(m, {id: 'tw', type: 'circle', source: 'tw', paint: {'circle-radius': ['case', is, 10, 7], 'circle-color': ['case', is, css('--read'), bg], 'circle-stroke-color': ['case', is, bg, ink], 'circle-stroke-width': 2.5}});
    add(m, {id: 'al', type: 'circle', source: 'al', paint: {'circle-radius': 8, 'circle-color': css('--stop'), 'circle-stroke-color': bg, 'circle-stroke-width': 2}});
    add(m, {id: 'twl', type: 'symbol', source: 'tw', minzoom: 12, layout: {'text-field': ['get', 'n'], 'text-font': font, 'text-size': 12, 'text-offset': [0, 1.1], 'text-anchor': 'top'}, paint: {'text-color': ink, 'text-halo-color': bg, 'text-halo-width': 2}});
  };
  const pick = (id: string | null) => { if (id && al.some(a => a.id === id)) { setRec(id); setSel(null); } else { setSel(id); setRec(null); } };
  const list = cells.filter(c => !find || `${c.cid} ${c.tac} ${c.operator ?? ''}`.toLowerCase().includes(find.toLowerCase()));
  return <><Head title="Towers" sub={d && `${num(cells.length)} cells, ${num(cells.reduce((a, c) => a + c.n, 0))} readings${heard.size ? `. Live: ${heard.size} heard now` : ''}`} right={<select className="fd" aria-label="Period" value={days} onChange={e => setDays(+e.target.value)}>{[1, 7, 30, 90, 365, 3650].map(n => <option key={n} value={n}>{n === 3650 ? 'All time' : n === 365 ? 'Last year' : `Last ${n === 1 ? 'day' : n + ' days'}`}</option>)}</select>} /><State of={q} />
    <div className="split"><div className="mn"><MapView draw={draw} layers={['tw', 'said', 'al']} pick={pick} at={[...placed.map(c => [c.lon, c.lat]), ...said.map(c => [c.known.lon, c.known.lat]), ...reads.slice(0, 500).map(r => [r.lon, r.lat])] as any} go={t?.lat != null ? [t.lon, t.lat] : t?.known ? [t.known.lon, t.known.lat] : spots?.spots[0] ? [spots.spots[0].lon, spots.spots[0].lat] : null}>
      <div className="hud tl"><Chips items={[['towers', 'Towers'], ['signal', 'Signal where you were']]} on={L} set={k => { const n = new Set(L); n.has(k) ? n.delete(k) : n.add(k); setL(n); }} /></div><div className="hud bl"><div className="key"><span><Dot open /> tower, worked out from readings</span>{said.length > 0 && <span><Dot /> tower, from another source</span>}<span><Dot c="var(--dim)" /> reading, bigger is stronger</span>{t && <span><Dot c="var(--ok)" /> where this one was heard</span>}<span><Dot c="var(--stop)" /> alert</span></div></div></MapView></div>
      <div className="pan">{rec ? <RecordPanel id={rec} back={() => setRec(null)} /> : t ? <div className="pad"><button className="link" style={{margin: '-4px 0 4px -4px'}} onClick={() => setSel(null)}><Icon n="arrow-left" /> All towers</button><h2>Cell {t.cid}</h2><p className="dim">{t.operator ?? 'Operator not sent'}, heard {num(t.n)} times</p>
        <h3>Identity</h3><KV of={{Type: t.radio, 'Network code': <span className="mono">{t.mcc}-{t.mnc}</span>, 'Area code': <span className="mono">{t.tac}</span>, 'Worked out': <>{basis(t.place) ?? (t.rec ? 'No reading had a place' : 'Known once the scan is stored')}{t.lat != null && <><br /><span className="mono">{t.lat.toFixed(4)}, {t.lon.toFixed(4)}</span></>}</>,
          [t.known ? by(t) : '']: t.known && <><span className="mono">{t.known.lat.toFixed(4)}, {t.known.lon.toFixed(4)}</span>{t.known.off > 0 && `, within about ${far(t.known.off)}`}</>, Distance: ta && `About ${far(ta.metres + ta.within / 2)} on ${when(ta.at)}, measured by timing advance. Direction not known`, 'Right now': t.now && `${t.now} dBm`, 'Best signal': `${t.best} dBm`, 'Usual signal': `${t.mean} dBm`}} />
        <Track what="cell" id={t.cell} />
        {mine.length > 0 && <><h3>Signal where you heard it <span>{mine.length} readings</span></h3><Hist v={mine.map(r => r.dbm)} /></>}</div>
        : <><div className="pad" style={{paddingBottom: 8}}><input className="fd" placeholder="Cell, area or operator" aria-label="Find a tower" value={find} onChange={e => setFind(e.target.value)} /></div>
          {al.map(a => <button key={a.id} className="li" onClick={() => pick(a.id)}><Icon n="triangle-alert" c="c-stop" /><span><b>{a.body.title}</b><small>{when(a.at)}</small></span></button>)}
          {list.slice(0, 300).map(c => <button key={c.cell} className="li" onClick={() => pick(c.cell)}><Icon n="radio-tower" /><span><b>Cell {c.cid}</b><small>{[c.radio, c.operator, `area ${c.tac}`].filter(Boolean).join(', ')}</small><small>{c.now ? `${stamp(c.first)} to now` : period(c.first, c.last)}</small></span><span className="mono dim" style={{textAlign: 'right'}}>{c.now ? `${c.now} dBm` : num(c.n)}<small>{c.now ? 'now' : 'readings'}</small></span></button>)}
          {d && !cells.length && <Empty title="No towers in this period">Turn on towers in the app, or choose a longer period.</Empty>}</>}</div></div></>;
}
