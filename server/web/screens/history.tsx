'use client';
import {useMemo, useState} from 'react';
import {api, qs, useData} from '@/lib/api';
import {clamp, DAY, date, num, span, time, when} from '@/lib/format';
import {attempt, Chips, Empty, Head, Icon, KV, State, Strip, Tabs, To} from '@/components/ui';
import {useShell} from '@/components/shell';

const mid = (t: any) => new Date(t).setHours(0, 0, 0, 0), slot = (t: any) => 89 - clamp(Math.round((mid(Date.now()) - mid(t)) / DAY), 0, 89);

function Site({site, A, along, gone}: {site: string; A: any[]; along: [string, number][]; gone: () => void}) {
  const s = useShell(), c = Array(90).fill(0), h = Array(24).fill(0);
  A.forEach(v => { c[slot(v.at)]++; h[new Date(v.at).getHours()]++; });
  const pages = A.flatMap(v => v.pages);
  return <div className="pad"><h2 className="brk">{site}</h2><p className="dim">{num(A.length)} visits in 90 days</p><h3>Visits <span>a day</span></h3><Strip v={c} w={344} h={40} label="Visits a day" /><h3>Time of day</h3><Strip v={h} w={344} h={40} label="Visits by hour" /><div className="row mono dim" style={{justifyContent: 'space-between', fontSize: 12}}><span>00</span><span>06</span><span>12</span><span>18</span><span>24</span></div>
    <h3>Details</h3><KV of={{'First visit': when(A[A.length - 1].at), Devices: [...new Set(A.map(v => s.name(v.device)))].join(', '), Browser: [...new Set(A.map(v => v.app))].join(', ')}} />
    {pages.length > 0 && <><h3>Pages <span>from decrypted traffic</span></h3>{pages.slice(0, 30).map((p: any) => <p key={p.id} className="brk" style={{padding: '3px 0'}}><To page="traffic" r={p.id}>{p.url}</To></p>)}</>}
    <h3>Loaded right after it</h3>{along.map(([t, n]) => <div key={t} className="row n" style={{padding: '5px 0', borderTop: '1px solid var(--line)'}}><span className="tag c-leak">tracker</span><span className="grow brk"><To page="traffic" r={t}>{t}</To></span><span className="mono dim">{n}</span></div>)}{!along.length && <p className="dim">No trackers.</p>}
    <div style={{marginTop: 16}}><button className="btn red" onClick={async () => { const r = await attempt(() => api('/history/forget', {method: 'POST', body: {site}, why: `This deletes every browser record for ${site}. Evidence stays.`}), 'Forgotten.'); if (r) gone(); }}>Forget this site</button></div></div>;
}
function Sites() {
  const s = useShell(), q = useData(`/history/sites${qs({device: s.device})}`), [find, setFind] = useState(''), [day, setDay] = useState<number | null>(null), [sel, setSel] = useState<string | null>(null);
  const A: any[] = useMemo(() => (q.data?.visits ?? []).filter((v: any) => !find || v.site.includes(find.toLowerCase())), [q.data, find]), c = Array(90).fill(0);
  A.forEach(v => c[slot(v.at)]++);
  const M = Math.max(...c, 1), L = A.filter(v => day == null || slot(v.at) === day).slice(0, 500), site = sel && A.some(v => v.site === sel) ? sel : A[0]?.site;
  if (q.data && !q.data.visits.length) return <Empty title="No visits yet">Visits are worked out from a browser’s connections. They need network activity turned on in the app.</Empty>;
  let last = '';
  return <><State of={q} /><div className="split"><div className="mn"><div className="pad" style={{paddingBottom: 10}}><div className="row" style={{marginBottom: 10}}><input className="fd" style={{flex: 1, minWidth: 180}} placeholder="Site" aria-label="Filter history" value={find} onChange={e => setFind(e.target.value)} /><span className="dim">{num(day == null ? A.length : c[day])} visits {day == null ? 'in 90 days' : `on ${date(Date.now() - (89 - day) * DAY)}`}{day != null && <> <button className="link" onClick={() => setDay(null)}>Show all days</button></>}</span></div>
    <svg viewBox="0 0 900 48" preserveAspectRatio="none" width="100%" height="48" role="img" aria-label="Visits a day, 90 days">{c.map((v, i) => <g key={i} data-tip={`${date(Date.now() - (89 - i) * DAY)}: ${v} visits`} style={{cursor: 'pointer'}} onClick={() => setDay(day === i ? null : i)}><rect x={i * 10} width="10" height="48" fill="transparent" /><rect x={i * 10 + 1} y={48 - v / M * 46} width="8" height={v / M * 46} fill="var(--ink)" opacity={day == null || day === i ? 1 : .22} /></g>)}</svg></div>
    <div className="scroll wide" style={{borderTop: '1px solid var(--line)'}}>{L.length ? <table><thead><tr><th>Time</th><th>Site</th><th className="r opt">Connections</th><th className="r">Lasted</th><th className="opt">Device</th></tr></thead><tbody>{L.flatMap((v, i) => { const D = date(v.at, {weekday: 'long', day: 'numeric', month: 'long'}), n = D !== last; last = D; const t = (q.data.with[v.site] ?? []).length;
      return [n && <tr key={D}><td colSpan={5} style={{paddingTop: 16}}><b>{D}</b></td></tr>, <tr key={i} data-k="" aria-selected={v.site === site} onClick={() => setSel(v.site)}><td className="mono">{time(v.at)}</td><td><button className="link" style={{color: 'inherit', fontWeight: 500}}>{v.site}</button>{t > 0 && <> <span className="tag c-leak">{t} tracker{t > 1 && 's'}</span></>}</td><td className="r mono opt">{v.connections}</td><td className="r mono">{span((+new Date(v.until) - +new Date(v.at)) / 1e3)}</td><td className="opt dim">{s.name(v.device)}</td></tr>]; })}</tbody></table> : q.data && <Empty title="No visits match">Clear the search or choose another day.</Empty>}</div></div>
    <div className="pan">{site && <Site site={site} A={(q.data?.visits ?? []).filter((v: any) => v.site === site)} along={q.data.with[site] ?? []} gone={() => { setSel(null); q.reload(); }} />}</div></div></>;
}
function Opened() {
  const s = useShell(), q = useData<any[]>(`/history/apps${qs({device: s.device})}`), [sel, setSel] = useState<string | null>(null);
  if (!q.data) return <State of={q} />;
  const U = q.data.filter(u => slot(u.at) > 75).map(u => ({...u, d: 89 - slot(u.at), m: (+new Date(u.at) - mid(u.at)) / 6e4, l: u.until ? (+new Date(u.until) - +new Date(u.at)) / 6e4 : 1}));
  if (!U.length) return <Empty title="No app use in the last 14 days">App use is recorded while a capture sequence runs, and needs Android’s usage access.</Empty>;
  const T = Object.entries(U.reduce((a: Record<string, {n: string; t: number; c: number}>, u) => { (a[u.app] ??= {n: u.name, t: 0, c: 0}).t += u.l; a[u.app].c++; return a; }, {})).sort((a, b) => b[1].t - a[1].t), app = sel ?? T[0][0], X = (m: number) => 96 + m / 1440 * 854, M = T[0][1].t, B = U.filter(u => u.app === app).map(u => u.l).sort((a, b) => a - b);
  return <div className="split"><div className="scroll"><div className="pad"><div style={{marginBottom: 14}}><Chips items={T.slice(0, 12).map(([k, v]) => [k, v.n])} on={app} set={setSel} /></div><div className="wide"><svg viewBox="0 0 950 364" width="100%" style={{minWidth: 640}} role="img" aria-label="When apps were open, 14 days">{[0, 6, 12, 18, 24].map(h => <g key={h}><path d={`M${X(h * 60)} 16V352`} stroke="var(--line)" /><text x={X(h * 60)} y="10" textAnchor={h === 24 ? 'end' : h ? 'middle' : 'start'}>{String(h).padStart(2, '0')}:00</text></g>)}{Array.from({length: 14}, (_, d) => <text key={d} x="0" y={d * 24 + 34}>{date(Date.now() - d * DAY, {weekday: 'short', day: 'numeric'})}</text>)}{U.map((u, i) => <rect key={i} x={X(u.m)} y={u.d * 24 + 21} width={Math.max(2, Math.min(u.l, 1440 - u.m) / 1440 * 854)} height="17" fill="var(--ink)" opacity={u.app === app ? 1 : .13} data-tip={`${u.name}, ${span(u.l * 60)}`} />)}</svg></div></div></div>
    <div className="pan"><div className="pad"><h3 className="f">Time open <span>14 days</span></h3>{T.slice(0, 12).map(([k, v]) => <div key={k} style={{padding: '6px 0'}}><div className="row" style={{justifyContent: 'space-between'}}><span>{v.n}</span><span className="mono">{span(v.t * 60)}</span></div><div style={{height: 6, marginTop: 3, background: 'var(--ink)', opacity: k === app ? 1 : .3, width: `${Math.max(1, v.t / M * 100)}%`}} /></div>)}<h3>{T.find(t => t[0] === app)?.[1].n}</h3><KV of={{Opened: `${B.length} times`, 'Usual stay': B.length && span(B[B.length >> 1] * 60), 'Times come from': 'Android’s usage access, a few seconds off'}} /><p style={{marginTop: 10}}><To page="apps" r={app}><Icon n="package" /> App record</To></p></div></div></div>;
}
export default function History() {
  const [tab, set] = useState('sites');
  return <><Head title="History"><Tabs items={[['sites', 'Sites'], ['apps', 'Apps opened']]} on={tab} set={set} /></Head><div className="fill">{tab === 'sites' ? <Sites /> : <Opened />}</div></>;
}
