'use client';
import Link from 'next/link';
import {useEffect, useMemo, useRef, useState} from 'react';
import {qs, useData, useLive} from '@/lib/api';
import {appName, clamp, clock, num, size, span, time, truthy, when} from '@/lib/format';
import {AddTo, Empty, go, Head, Icon, KV, State, Tabs, To} from '@/components/ui';
import {RecordPanel} from '@/components/record';
import {useRef_, useShell} from '@/components/shell';

const ENDED: Record<string, string> = {owner: 'You stopped it', last_step: 'Last step finished', vpn_revoked: 'Another VPN app took over', android: 'Android stopped it'};
const GAP: Record<string, string> = {locked: 'Lab locked', vpn: 'Another VPN app was on', no_network: 'No network', android: 'Android stopped the app', queue_full: 'The phone’s queue was full'};
const STEP: Record<string, string> = {open: 'square-arrow-out-up-right', wait: 'timer', mark: 'flag', lock: 'lock', stop: 'square'};
const stepName = (x: any) => x.label ?? ({open: `Open ${x.app ?? 'the app'}`, wait: `Wait ${span(x.s ?? 0)}`, lock: `Screen off${x.min ? ` for ${x.min} min` : ''}`, stop: 'Stop', mark: 'Mark'} as any)[x.type] ?? x.type;
const appOf = (a: any) => (typeof a === 'string' ? appName(a) : a?.name ?? appName(a?.pkg ?? a?.app));
const LX = 196, RX = 724;

/* What is arriving now: apps on the left, servers on the right */
function Now({on, paused}: {on: Set<string>; paused: boolean}) {
  const s = useShell(), [rows, setRows] = useState<any[]>([]), [iso, setIso] = useState<string | null>(null), [sel, setSel] = useState<string | null>(null), [sec, setSec] = useState<number[]>(() => Array(60).fill(0)), count = useRef(0), svg = useRef<SVGSVGElement>(null), stop = useRef(paused);
  stop.current = paused;
  const start = useData<{records: any[]}>(`/records${qs({kind: 'flow,http', since: useMemo(() => new Date(Date.now() - 10 * 6e4).toISOString(), []), device: s.device, limit: 100})}`);
  useEffect(() => { if (start.data) setRows(r => (r.length ? r : start.data!.records)); }, [start.data]);
  useEffect(() => { setRows([]); setIso(null); }, [s.device]);
  useEffect(() => { const t = setInterval(() => { const n = count.current; count.current = 0; if (!stop.current) setSec(v => [...v.slice(1), n]); }, 1000); return () => clearInterval(t); }, []);
  useLive(m => {
    if (m.type !== 'records' || stop.current || (s.device && m.device !== s.device)) return;
    const L = m.records.filter((r: any) => r.kind === 'flow' || r.kind === 'http').map((r: any) => ({...r, device: m.device}));
    if (!L.length) return;
    count.current += L.length;
    setRows(v => [...L.reverse(), ...v.filter(x => !L.some((y: any) => y.id === x.id))].slice(0, 400));
    L.slice(0, 40).forEach((r: any, i: number) => setTimeout(() => fly(r), i * 60));
  });
  const top = (k: (r: any) => string) => [...rows.reduce((a, r) => a.set(k(r), (a.get(k(r)) ?? 0) + 1), new Map<string, number>())].sort((a: any, b: any) => b[1] - a[1]).slice(0, 8).map((x: any) => x[0] as string);
  const A = top(r => r.app ?? 'Unnamed app'), H = top(r => r.host ?? r.body.ip ?? 'No name'), n = Math.max(A.length, H.length, 3), Y = (i: number, k: number) => 24 + (i + .5) * (n * 42) / Math.max(k, 1);
  const curve = (a: number, h: number) => `M${LX} ${Y(a, A.length)}C${LX + 220} ${Y(a, A.length)},${RX - 220} ${Y(h, H.length)},${RX} ${Y(h, H.length)}`;
  const pairs = new Map<string, {a: number; h: number; z: number; t: boolean}>();
  rows.forEach(r => { const a = A.indexOf(r.app ?? 'Unnamed app'), h = H.indexOf(r.host ?? r.body.ip ?? 'No name'); if (a < 0 || h < 0) return; const k = `${a}-${h}`, p = pairs.get(k) ?? {a, h, z: 0, t: truthy(r.body.tracker)}; p.z += Number(r.body.out ?? 0) + Number(r.body.in ?? 0); pairs.set(k, p); });
  const hit = (a: string, h: string) => !iso || iso === 'a' + a || iso === 'h' + h;
  const fly = (r: any) => {
    const el = svg.current, p = el?.querySelector<SVGPathElement>(`[data-p="${CSS.escape(`${r.app ?? 'Unnamed app'}|${r.host ?? r.body.ip ?? 'No name'}`)}"]`);
    if (!p || matchMedia('(prefers-reduced-motion:reduce)').matches) return;
    const out = Number(r.body.out ?? 0) > Number(r.body.in ?? 0), d = document.createElementNS('http://www.w3.org/2000/svg', 'circle');
    d.setAttribute('r', String(clamp(2.5 + Math.log10(Number(r.body.out ?? 0) + Number(r.body.in ?? 0) + 1) * .6, 3, 6)));
    d.setAttribute('fill', truthy(r.body.tracker) ? 'var(--leak)' : r.kind === 'http' ? 'var(--read)' : 'var(--ink)');
    d.style.offsetPath = `path("${p.getAttribute('d')}")`;
    el!.append(d);
    d.animate([{offsetDistance: out ? '0%' : '100%'}, {offsetDistance: out ? '100%' : '0%'}], {duration: 1100}).onfinish = () => d.remove();
  };
  const L = rows.filter(r => hit(r.app ?? 'Unnamed app', r.host ?? r.body.ip ?? 'No name')), max = Math.max(...sec, 4), press = (k: string) => ({tabIndex: 0, role: 'button', style: {cursor: 'pointer'}, onClick: () => setIso(iso === k ? null : k), onKeyDown: (e: any) => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); setIso(iso === k ? null : k); } }});
  const names = s.devices.filter(d => on.has(d.id)).map(d => d.name);
  if (!rows.length) return <Empty title={on.size ? 'Connected, nothing yet' : 'No phone is forwarding'}>{on.size ? `${names.join(', ')} is connected. Its next connection appears here.` : 'Turn on live forwarding in the app, under Capture sequence. Traffic then appears here within a second or two. The phone’s own route does not change, this is a copy.'}</Empty>;
  return <div className="split"><div className="mn"><div className="pad" style={{paddingBottom: 4}}><div className="wide"><svg ref={svg} viewBox={`0 0 960 ${n * 42 + 40}`} width="100%" style={{minWidth: 680, maxHeight: '46vh'}} role="img" aria-label="Apps and the servers they contact">
      {[...pairs.values()].map(p => <path key={`${p.a}-${p.h}`} data-p={`${A[p.a]}|${H[p.h]}`} d={curve(p.a, p.h)} fill="none" stroke={p.t ? 'var(--leak)' : 'var(--ink)'} strokeWidth={clamp(Math.log10(p.z + 1) * 1.6, 1, 12)} opacity={hit(A[p.a], H[p.h]) ? .2 : .04} data-tip={`${appName(A[p.a])} to ${H[p.h]}, ${size(p.z)}`} />)}
      {A.map((a, i) => { const y = Y(i, A.length), sl = iso === 'a' + a; return <g key={a} {...press('a' + a)} aria-label={`Only ${appName(a)}`}><rect x="0" y={y - 17} width={LX} height="34" rx="8" fill={`var(--${sl ? 'ink' : 'p1'})`} /><text className="t" x="12" y={y + 5} style={{font: '600 13.5px Archivo', fill: sl ? 'var(--bg)' : undefined}}>{(x => x.length > 24 ? x.slice(0, 23) + '…' : x)(appName(a))}</text></g>; })}
      {H.map((h, i) => { const y = Y(i, H.length), sl = iso === 'h' + h; return <g key={h} {...press('h' + h)} aria-label={`Only ${h}`}><rect x={RX} y={y - 16} width="236" height="32" rx="8" fill={`var(--${sl ? 'ink' : 'p1'})`} /><text className="t" x={RX + 12} y={y + 5} style={{fontSize: 13.5, fill: sl ? 'var(--bg)' : undefined}}>{h.length > 30 ? '…' + h.slice(-29) : h}</text></g>; })}</svg></div></div>
      <div className="pad" style={{paddingTop: 6, paddingBottom: 8}}><div className="h3" style={{margin: '0 0 4px'}}>Connections a second <span>last minute</span></div><svg viewBox="0 0 600 40" preserveAspectRatio="none" width="100%" height="40" aria-hidden="true">{sec.map((v, i) => v ? <rect key={i} x={i * 10 + 1} y={40 - v / max * 38} width="8" height={v / max * 38} fill="var(--ink)" /> : null)}</svg></div>
      <div className="scroll wide" style={{borderTop: '1px solid var(--line)'}}><table><thead><tr><th>Time</th><th className="opt">App</th><th>Address</th><th className="r opt">Answer</th><th className="r">Sent</th><th className="r">Received</th></tr></thead><tbody>{L.slice(0, 100).map(r => <tr key={r.id} data-k="" aria-selected={sel === r.id} onClick={() => setSel(r.id)}><td className="mono">{time(r.at, true)}</td><td className="opt">{appName(r.app)}</td><td className="mono brk"><button className="link" style={{color: 'inherit', fontWeight: 400}}>{r.body.method && <b>{r.body.method} </b>}{r.host ?? r.body.ip ?? 'No name'}<span className="dim">{r.body.path}</span></button>{truthy(r.body.tracker) && <> <span className="tag c-leak">tracker</span></>}</td><td className="r mono opt">{r.body.status}</td><td className="r mono">{r.body.out != null && size(r.body.out)}</td><td className="r mono">{r.body.in != null && size(r.body.in)}</td></tr>)}</tbody></table></div></div>
    <div className="pan">{sel ? <RecordPanel id={sel} back={() => setSel(null)} /> : <div className="pad"><h2>{names.length ? names.join(', ') : 'Not forwarding now'}</h2><p className="dim">{names.length ? 'Forwarding a live copy' : 'Shown here are the last 10 minutes that arrived.'}</p><h3>In this window</h3><KV of={{Connections: num(rows.length), Requests: num(rows.filter(r => r.kind === 'http').length), 'To trackers': num(rows.filter(r => truthy(r.body.tracker)).length), Data: size(rows.reduce((a, r) => a + Number(r.body.out ?? 0) + Number(r.body.in ?? 0), 0))}} /><p className="dim" style={{marginTop: 12, fontSize: 13}}>Capture starts, stops and steps are controlled on the phone. Choose an app or a server to see only its traffic.</p></div>}</div></div>;
}
/* One finished sequence on one time line */
function Line({q, rows}: {q: any; rows: any[]}) {
  const b = q.body, t0 = Number(b.start ?? +new Date(q.at)), t1 = Number(b.end ?? Math.max(t0 + 6e4, ...rows.map(r => +new Date(r.at)))), len = Math.max(1, t1 - t0), X = (t: number) => 110 + clamp((t - t0) / len, 0, 1) * 840, N = 120, v = Array(N).fill(0);
  rows.forEach(r => { const i = Math.floor((+new Date(r.at) - t0) / len * N); if (i >= 0 && i < N) v[i]++; });
  const M = Math.max(...v, 1), steps: any[] = b.steps ?? [], gaps: any[] = b.quality?.gaps ?? [], lock = steps.find(x => x.type === 'lock'); let last = -999;
  return <svg viewBox="0 0 960 196" width="100%" style={{minWidth: 680}} role="img" aria-label="The sequence on one time line"><defs><pattern id="gp" width="7" height="7" patternUnits="userSpaceOnUse" patternTransform="rotate(45)"><path d="M0 0V7" stroke="var(--waitt)" strokeWidth="2" /></pattern></defs>
    {[0, .25, .5, .75, 1].map(f => <g key={f}><path d={`M${110 + f * 840} 20V176`} stroke="var(--line)" /><text x={110 + f * 840} y="192" textAnchor={f === 1 ? 'end' : f ? 'middle' : 'start'}>{clock(len * f / 1e3)}</text></g>)}
    <text className="t" x="0" y="49" style={{font: '13px Archivo'}}>Screen</text><rect x="110" y="34" width={Math.max(3, (lock ? X(lock.at) : 950) - 110)} height="22" fill="var(--ink)" />{lock && <><rect x={X(lock.at)} y="34" width={950 - X(lock.at)} height="22" fill="var(--p2)" /><text className="t" x={Math.min(860, X(lock.at) + 10)} y="49" style={{font: '13px Archivo'}}>Screen off</text></>}
    <text className="t" x="0" y="118" style={{font: '13px Archivo'}}>Connections</text>{v.map((y, i) => y ? <rect key={i} x={110 + i * 7} y={140 - y / M * 68} width="5.6" height={y / M * 68} fill="var(--ink)" data-tip={`${y} around ${clock((i + .5) / N * len / 1e3)}`} /> : null)}<path d="M110 140H950" stroke="var(--line)" />
    {gaps.map((g, i) => <rect key={i} x={X(g.from)} y="68" width={Math.max(6, X(g.to) - X(g.from))} height="72" fill="url(#gp)" data-tip={`Not recorded: ${GAP[g.reason] ?? g.reason}, ${span((g.to - g.from) / 1e3)}`} />)}
    <text className="t" x="0" y="164" style={{font: '13px Archivo'}}>Marks</text>{steps.filter(x => x.type === 'mark').map((m, i) => { const x = X(m.at), show = x - last > 110; if (show) last = x; return <g key={i}><path d={`M${x} 20V160`} stroke="var(--read)" strokeWidth="1.5" data-tip={m.label} />{show && <text x={x + 5} y="164" style={{fill: 'var(--read)', font: '13px Archivo'}}>{m.label}</text>}</g>; })}</svg>;
}
function Sequences({list, first}: {list: any[]; first: string | null}) {
  const s = useShell(), [sel, setSel] = useState(first), q = list.find(x => x.id === sel) ?? list[0], rows = useData<{records: any[]}>(q ? `/records${qs({session: q.id, kind: 'flow,http', limit: 1000, oldest_first: true})}` : null);
  useEffect(() => { if (first) setSel(first); }, [first]);
  if (!q) return <Empty title="No sequences yet">Start a capture sequence in the app. It records network, apps and steps while you use the phone, then sends everything here.</Empty>;
  const b = q.body, Q = b.quality ?? {}, t0 = Number(b.start ?? +new Date(q.at)), len = b.end ? (b.end - t0) / 1e3 : null, lost = (Q.gaps ?? []).reduce((a: number, g: any) => a + (g.to - g.from) / 1e3, 0);
  return <div className="split"><div className="scroll"><div className="wide"><table><thead><tr><th>Sequence</th><th className="opt">Device</th><th className="r">Length</th><th className="r opt">Connections</th><th>Analysis</th></tr></thead><tbody>{list.map(x => <tr key={x.id} data-k="" aria-selected={x === q} onClick={() => setSel(x.id)}><td><button className="link" style={{color: 'inherit'}}>{x.body.name ?? 'Unnamed'}</button><small>{when(x.at)}</small></td><td className="opt">{s.name(x.device)}</td><td className="r mono">{x.body.end ? span((x.body.end - (x.body.start ?? +new Date(x.at))) / 1e3) : 'running'}</td><td className="r mono opt">{num(x.flows + x.requests)}</td><td>{x.run ? <span className={x.run.state === 'finished' ? 'c-ok' : ''}>{x.run.state === 'finished' ? 'Done' : x.run.state.replace('_', ' ')}</span> : <span className="dim">Not yet</span>}</td></tr>)}</tbody></table></div>
      <div className="pad" style={{paddingTop: 22}}><div className="h3" style={{margin: '0 0 8px'}}>{b.name}</div><div className="wide"><Line q={q} rows={rows.data?.records ?? []} /></div></div>{b.steps?.length > 0 && <><div className="pad" style={{paddingTop: 4, paddingBottom: 2}}><div className="h3" style={{margin: 0}}>Steps</div></div>{b.steps.map((x: any, i: number) => <div key={i} className="li"><Icon n={STEP[x.type] ?? 'flag'} /><span>{stepName(x)}</span><span className="mono dim">{x.at && clock((x.at - t0) / 1e3)}</span></div>)}</>}</div>
    <div className="pan"><div className="pad"><h2>{b.name}</h2><p className="dim">{when(q.at)}, {s.name(q.device)}</p>{b.intent && <><h3>What to look for</h3><p>{b.intent}</p></>}<div className="row" style={{marginTop: 14}}>{q.run ? <Link className="btn" href={go('analysis', q.run.id)}><Icon n="bot" /> Open the analysis</Link> : <Link className="btn" href={go('analysis', `new:s:${q.id}`)}><Icon n="bot" /> Analyse it</Link>}<AddTo of={{ref_kind: 'record', ref: q.id, title: b.name ?? 'Capture sequence'}} /></div>
      <h3>What was recorded</h3><KV of={{Apps: (b.apps ?? []).map(appOf).join(', ') || 'All apps', Length: len ? span(len) : 'Still running', Connections: num(q.flows), Requests: num(q.requests), 'All records': num(q.records), Ended: b.ended && (ENDED[b.ended] ?? b.ended)}} /><h3>How complete it is</h3><KV of={{'Not recorded': lost ? <span className="c-wait">{span(lost)}{len ? `, ${Math.max(1, Math.round(lost / len * 100))}%` : ''}</span> : <span className="c-ok">No gaps reported</span>, Why: [...new Set((Q.gaps ?? []).map((g: any) => GAP[g.reason] ?? g.reason))].join('. '), 'Packets dropped': Q.dropped, 'Waiting on the phone': Q.queued}} /><p style={{marginTop: 12}}><To page="traffic">See it in Traffic</To></p></div></div></div>;
}
export default function Live() {
  const s = useShell(), ref = useRef_(), q = useData<any[]>(`/sessions${qs({device: s.device})}`), [tab, setTab] = useState(ref ? 'seq' : 'now'), [paused, setPaused] = useState(false), [on, setOn] = useState<Set<string>>(new Set());
  useEffect(() => { if (ref) setTab('seq'); }, [ref]);
  useEffect(() => setOn(new Set(s.devices.filter(d => d.live).map(d => d.id))), [s.devices]);
  useLive(m => { if (m.type === 'device') setOn(v => { const n = new Set(v); m.live ? n.add(m.device) : n.delete(m.device); return n; }); if (m.type === 'hello') setOn(new Set(m.live)); if (m.type === 'run' || (m.type === 'records' && m.records.some((r: any) => r.kind === 'session'))) q.reload(); });
  return <><Head title="Live" right={tab === 'now' && on.size > 0 && <button className="btn o" onClick={() => setPaused(!paused)}><Icon n={paused ? 'play' : 'pause'} /> {paused ? 'Resume' : 'Pause'}</button>}><Tabs items={[['now', 'Live now'], ['seq', 'Sequences', q.data?.length ?? null]]} on={tab} set={setTab} /></Head><div className="fill">{tab === 'now' ? <Now on={on} paused={paused} /> : q.data ? <Sequences list={q.data} first={ref} /> : <State of={q} />}</div></>;
}
