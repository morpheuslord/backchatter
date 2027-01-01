'use client';
import {useEffect, useState} from 'react';
import {qs, useData} from '@/lib/api';
import {clock, num, time} from '@/lib/format';
import {Chips, Empty, Head, Icon, State} from '@/components/ui';
import {KIND, kindOf, RecordPanel, titleOf} from '@/components/record';
import {useRef_, useShell} from '@/components/shell';

const local = (d: Date) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
const LANE: [string, string[]][] = [['Alerts', ['alert', 'tower.alert', 'wifi.alert', 'sat.alert']], ['Connections', ['flow', 'http']], ['App use', ['app.use', 'session']], ['App changes', ['app', 'app.change', 'cert', 'server', 'finding']], ['Places', ['tower.seen', 'wifi.seen', 'wifi.link', 'sat.seen', 'sat.fix']], ['NFC and radio', ['nfc.read', 'nfc.reader', 'nfc.tag', 'capture', 'board.job']], ['Events and tools', ['event', 'tool.run']]];

export default function Timeline() {
  const s = useShell(), ref = useRef_(), [day, setDay] = useState(local(new Date())), [lane, setLane] = useState(''), [sel, setSel] = useState<string | null>(null);
  const one = useData(ref ? `/records/${ref}` : null);
  useEffect(() => { if (ref) setSel(ref); }, [ref]);
  useEffect(() => { if (one.data) setDay(local(new Date(one.data.at))); }, [one.data]);
  const start = new Date(day + 'T00:00'), q = useData(`/timeline${qs({day: start.toISOString(), device: s.device})}`), d = q.data;
  const move = (n: number) => { const x = new Date(start); x.setDate(x.getDate() + n); setDay(local(x)); };
  const L = LANE.map(([n, ks]) => { const v = Array(144).fill(0); d?.lanes.forEach((l: any) => { if (ks.includes(l.kind) && l.slot >= 0 && l.slot < 144) v[l.slot] += l.n; }); return {n, ks, v, sum: v.reduce((a, b) => a + b, 0)}; }).filter(l => l.sum), items = (d?.items ?? []).filter((r: any) => !lane || LANE.find(l => l[0] === lane)![1].includes(r.kind));
  const X = (i: number) => 128 + i / 144 * 822;
  return <><Head title="Timeline" right={<><button className="btn o" onClick={() => move(-1)} aria-label="Day before"><Icon n="arrow-left" /></button><input className="fd" type="date" style={{width: 'auto'}} aria-label="Day" value={day} max={local(new Date())} onChange={e => e.target.value && setDay(e.target.value)} /><button className="btn o" disabled={day >= local(new Date())} onClick={() => move(1)} aria-label="Day after"><Icon n="chevron-right" /></button></>} /><State of={q} />
    <div className="split"><div className="scroll">{L.length > 0 && <div className="pad"><div className="wide"><svg viewBox={`0 0 960 ${L.length * 36 + 26}`} width="100%" style={{minWidth: 680}} role="img" aria-label="What happened when">{[0, 6, 12, 18, 24].map(h => <g key={h}><path d={`M${X(h * 6)} 0V${L.length * 36}`} stroke="var(--line)" /><text x={X(h * 6)} y={L.length * 36 + 18} textAnchor={h === 24 ? 'end' : h ? 'middle' : 'start'}>{String(h).padStart(2, '0')}:00</text></g>)}
      {L.map((l, j) => { const M = Math.max(...l.v); return <g key={l.n}><text className="t" x="0" y={j * 36 + 22} style={{font: '13px Archivo'}}>{l.n}</text>{l.v.map((n, i) => n ? <rect key={i} x={X(i) + .5} y={j * 36 + 30 - Math.max(4, n / M * 24)} width="4.7" height={Math.max(4, n / M * 24)} fill={l.n === 'Alerts' ? 'var(--stop)' : 'var(--ink)'} data-tip={`${clock(i * 600).replace(/:00$/, '') || '0:00'}, ${num(n)}`} /> : null)}</g>; })}</svg></div></div>}
      {d && !L.length && <Empty title="Nothing on this day">Choose another day. The phone may still hold records it has not sent.</Empty>}
      {(d?.items.length ?? 0) > 0 && <><div className="pad" style={{paddingBottom: 10}}><Chips items={[['', 'Everything'], ...L.filter(l => d.items.some((r: any) => l.ks.includes(r.kind))).map(l => [l.n, l.n] as any)]} on={lane} set={setLane} /></div>{items.map((r: any) => <button key={r.id} className="li" aria-pressed={sel === r.id} onClick={() => setSel(r.id)}><Icon n={kindOf(r.kind)[1]} c={r.kind.endsWith('alert') ? 'c-stop' : ''} /><span><b className="brk">{titleOf(r)}</b><small>{KIND[r.kind]?.[0]}{r.body.detail && `. ${String(r.body.detail).slice(0, 120)}`}</small></span><span className="mono dim">{time(r.at, true)}</span></button>)}</>}</div>
      <div className="pan">{sel ? <RecordPanel id={sel} /> : <div className="pad dim">Choose an item to see it.</div>}</div></div></>;
}
