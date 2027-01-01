'use client';
import {useEffect, useState} from 'react';
import {qs, useData} from '@/lib/api';
import {date, num, when} from '@/lib/format';
import {add, css, fc, font, ln, pt, ring, src, type Map_} from '@/lib/map';
import {Chips, Empty, Head, Icon, KV, State} from '@/components/ui';
import {Dot, MapView} from '@/components/map';
import {RecordPanel} from '@/components/record';
import {useRef_, useShell} from '@/components/shell';

const weak = (n: any) => /open|wep|^wpa$|none/i.test(n.security ?? '') && !/wpa[23]/i.test(n.security ?? ''), band = (c: number) => (c > 14 ? '5' : '2.4');
function Channels({nets, five, sel, pick}: {nets: any[]; five: boolean; sel: string | null; pick: (b: string) => void}) {
  const L = nets.filter(a => a.channel > 14 === five), lo = five ? 32 : -1, hi = five ? 177 : 16, X = (c: number) => 10 + (c - lo) / (hi - lo) * 324, Y = (v: number) => 120 - Math.max(0, Math.min(1, (v + 100) / 65)) * 106, w = five ? 4 : 2;
  return <svg viewBox="0 0 344 142" role="img" aria-label="Channels in use">{L.map(a => { const x = X(a.channel), W = X(a.channel + w) - x, y = Y(a.best), s = a.bssid === sel, c = s ? 'var(--read)' : 'var(--ink)';
    return <path key={a.bssid} onClick={() => pick(a.bssid)} style={{cursor: 'pointer'}} d={`M${x - W} 120C${x - W * .7} ${y},${x - W * .7} ${y},${x} ${y}S${x + W * .7} ${y},${x + W} 120`} fill={c} fillOpacity={s ? .25 : .05} stroke={c} strokeWidth={s ? 2 : 1} data-tip={`${a.ssid || 'Hidden name'}, channel ${a.channel}, ${a.best} dBm`} />; })}<path d="M0 120H344" stroke="var(--line)" />{(five ? [36, 64, 100, 132, 165] : [1, 6, 11, 13]).map(c => <text key={c} x={X(c)} y="137" textAnchor="middle">{c}</text>)}</svg>;
}
export default function Wifi() {
  const s = useShell(), ref = useRef_(), q = useData(`/wifi${qs({device: s.device})}`), d = q.data, [sel, setSel] = useState<string | null>(null), [rec, setRec] = useState<string | null>(null), [b, setB] = useState('2.4'), [find, setFind] = useState('');
  useEffect(() => { if (ref) /^[0-9a-f]{8}-[0-9a-f]{4}-/.test(ref) ? setRec(ref) : setSel(ref); }, [ref]);
  const N: any[] = d?.networks ?? [], A: any[] = d?.alerts ?? [], a = N.find(x => x.bssid === sel), at = N.filter(x => x.lat != null);
  const pick = (id: string | null) => { if (id && A.some(x => x.id === id)) { setRec(id); setSel(null); return; } setSel(id); setRec(null); const x = N.find(y => y.bssid === id); if (x) setB(band(x.channel)); };
  const draw = (m: Map_) => {
    const ink = css('--ink'), bg = css('--bg'), is = ['==', ['get', 'sel'], 1], open = ['==', ['get', 'open'], 1];
    src(m, 'ap', fc(at.map(x => pt([x.lon, x.lat], {id: x.bssid, n: x.ssid || 'Hidden name', open: weak(x) ? 1 : 0, sel: x.bssid === sel ? 1 : 0}))));
    src(m, 'rnd', fc(a?.lat != null && a.rounded_m ? [ln(ring([a.lon, a.lat], a.rounded_m / 1000))] : []));
    src(m, 'al', fc(A.filter(x => x.lat != null).map(x => pt([x.lon, x.lat], {id: x.id}))));
    add(m, {id: 'rnd', type: 'line', source: 'rnd', paint: {'line-color': ink, 'line-width': 1.2, 'line-dasharray': [2, 3]}});
    add(m, {id: 'ap', type: 'circle', source: 'ap', paint: {'circle-radius': ['case', is, 9, 6], 'circle-color': ['case', is, css('--read'), open, bg, ink], 'circle-stroke-color': ['case', open, ink, bg], 'circle-stroke-width': 2}});
    add(m, {id: 'al', type: 'circle', source: 'al', paint: {'circle-radius': 8, 'circle-color': css('--stop'), 'circle-stroke-color': bg, 'circle-stroke-width': 2}});
    add(m, {id: 'apl', type: 'symbol', source: 'ap', minzoom: 11, layout: {'text-field': ['get', 'n'], 'text-font': font, 'text-size': 12.5, 'text-offset': [0, .9], 'text-anchor': 'top'}, paint: {'text-color': ink, 'text-halo-color': bg, 'text-halo-width': 2}});
  };
  const L = N.filter(x => !find || `${x.ssid} ${x.bssid}`.toLowerCase().includes(find.toLowerCase()));
  return <><Head title="Wi-Fi" sub={d && `${num(N.length)} networks. Other people’s devices are never stored.`} /><State of={q} /><div className="split"><div className="mn"><MapView draw={draw} layers={['ap', 'al']} pick={pick} at={at.map(x => [x.lon, x.lat]) as any} go={a?.lat != null ? [a.lon, a.lat] : null}>
    <div className="hud bl"><div className="key"><span><Dot /> encrypted</span><span><Dot open /> open or weak</span><span><Dot c="var(--stop)" /> alert</span></div></div></MapView></div>
    <div className="pan">{rec ? <RecordPanel id={rec} back={() => setRec(null)} /> : <><div className="pad" style={{paddingBottom: 6}}><div className="row" style={{justifyContent: 'space-between'}}><div className="h3" style={{margin: 0}}>Channels</div><Chips items={[['2.4', '2.4 GHz'], ['5', '5 GHz']]} on={b} set={setB} /></div><Channels nets={N} five={b === '5'} sel={sel} pick={pick} /></div>
      {a ? <div className="pad" style={{borderTop: '1px solid var(--line)'}}><button className="link" style={{margin: '-4px 0 4px -4px'}} onClick={() => setSel(null)}><Icon n="arrow-left" /> All networks</button><h2 className="brk">{a.ssid || 'Hidden name'}</h2><h3>Details</h3><KV of={{Security: weak(a) ? <span className="c-wait">{a.security || 'Open'}, not safe</span> : a.security, Channel: a.channel, Hardware: <span className="mono">{a.bssid}</span>, 'Best signal': `${a.best} dBm`, Seen: `${num(a.n)} times`, 'First seen': when(a.first), 'Last seen': when(a.last), Place: a.lat == null ? 'Not sent' : a.rounded_m ? `Rounded to ${a.rounded_m >= 1000 ? a.rounded_m / 1000 + ' km' : a.rounded_m + ' m'} by the phone` : <span className="mono">{a.lat.toFixed(4)}, {a.lon.toFixed(4)}</span>}} /></div>
        : <><div className="pad" style={{paddingTop: 6}}><input className="fd" placeholder="Name or hardware address" aria-label="Find a network" value={find} onChange={e => setFind(e.target.value)} /></div>{A.map(x => <button key={x.id} className="li" onClick={() => pick(x.id)}><Icon n="triangle-alert" c="c-stop" /><span><b>{x.body.title}</b><small>{when(x.at)}</small></span></button>)}
          {L.slice(0, 300).map(x => <button key={x.bssid} className="li" onClick={() => pick(x.bssid)}><Icon n={weak(x) ? 'wifi-off' : 'wifi'} c={weak(x) ? 'c-wait' : ''} /><span><b className="brk">{x.ssid || 'Hidden name'}</b><small>{x.security ?? 'Security not sent'}, channel {x.channel}</small></span><span className="mono dim" style={{textAlign: 'right'}}>{x.best} dBm<small>{date(x.last)}</small></span></button>)}{d && !N.length && <Empty title="No networks yet">Turn on Wi-Fi sweeps in the app.</Empty>}</>}</>}</div></div></>;
}
