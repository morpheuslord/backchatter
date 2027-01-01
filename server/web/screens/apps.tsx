'use client';
import {useEffect, useState} from 'react';
import {qs, useData} from '@/lib/api';
import {date, num, size, truthy, when} from '@/lib/format';
import {AddTo, Empty, Head, Icon, KV, SEV, State, Strip, To} from '@/components/ui';
import {useRef_, useShell} from '@/components/shell';

function One({pkg}: {pkg: string}) {
  const s = useShell(), q = useData(`/apps/${encodeURIComponent(pkg)}${qs({device: s.device})}`), d = q.data;
  if (!d || d.pkg !== pkg) return <State of={q} />;
  const i = d.info;
  return <div className="pad"><h2>{i.name ?? pkg}</h2><p className="dim mono brk">{pkg}</p>
    {d.findings.length > 0 && <><h3>Findings</h3>{d.findings.map((f: any) => <p key={f.id} style={{padding: '3px 0'}}><Icon n={SEV[f.severity][1]} c={`c-${f.severity}`} /> <To page="findings" r={f.id}>{f.title}</To></p>)}</>}
    <h3>Package</h3><KV of={{Version: i.version, Signer: i.signer, 'Installed from': i.installer, Kind: i.category, 'Trackers built in': Array.isArray(i.trackers) ? (i.trackers.length ? <span className="c-leak">{i.trackers.map((t: any) => t.name ?? t).join(', ')}</span> : 'None found') : null, Permissions: Array.isArray(i.permissions) ? i.permissions.map((p: any) => String(p.name ?? p).replace('android.permission.', '')).join(', ') : null, 'Record from': d.seen && when(d.seen)}} />{!d.seen && <p className="dim">The phone has not sent this app’s record.</p>}
    <h3>Servers <span>{d.servers.length}</span></h3>{d.servers.slice(0, 40).map((x: any) => <div key={x.host} className="row n" style={{padding: '6px 0', borderTop: '1px solid var(--line)'}}><span className="grow brk"><To page="traffic" r={x.host}>{x.host}</To>{truthy(x.tracker) && <> <span className="tag c-leak">tracker</span></>}<small className="sub">{size(x.out)} sent, since {date(x.first)}</small></span><span className="mono">{num(x.n)}</span></div>)}{!d.servers.length && <p className="dim">No connections recorded.</p>}
    {d.hours.some((n: number) => n) && <><h3>Time of day <span>connections, UTC</span></h3><Strip v={d.hours} w={344} h={40} label="Connections by hour" /><div className="row mono dim" style={{justifyContent: 'space-between', fontSize: 12}}><span>00</span><span>06</span><span>12</span><span>18</span><span>24</span></div></>}
    {d.changes.length > 0 && <><h3>Changes</h3>{d.changes.map((c: any) => <div key={c.id} style={{padding: '6px 0', borderTop: '1px solid var(--line)'}}>{c.body.what}{c.body.from && <> from <span className="mono">{c.body.from}</span></>}{c.body.to && <> to <span className="mono">{c.body.to}</span></>}<small className="sub">{when(c.at)}</small></div>)}</>}
    {d.versions.length > 1 && <p style={{marginTop: 10}}><To page="devices" r={`version:${pkg}`}>Compare its {d.versions.length} versions</To></p>}
    <div style={{marginTop: 16}}><AddTo of={{ref_kind: 'app', ref: pkg, title: i.name ?? pkg}} /></div></div>;
}
export default function Apps() {
  const s = useShell(), ref = useRef_(), q = useData<any[]>(`/apps${qs({device: s.device})}`), [find, setFind] = useState(''), [sel, setSel] = useState<string | null>(null);
  useEffect(() => { if (ref) setSel(ref); }, [ref]);
  const L = (q.data ?? []).filter(a => a.pkg && (!find || `${a.name} ${a.pkg}`.toLowerCase().includes(find.toLowerCase()))), cur = sel ?? L[0]?.pkg;
  return <><Head title="Apps" sub={q.data && `${L.length} apps`} /><State of={q} /><div className="split"><div className="mn"><div className="pad" style={{paddingTop: 10, paddingBottom: 10, borderBottom: '1px solid var(--line)'}}><input className="fd" placeholder="Name or package" aria-label="Filter apps" value={find} onChange={e => setFind(e.target.value)} /></div>
    <div className="scroll wide">{L.length ? <table><thead><tr><th>App</th><th className="r">Servers</th><th className="r">Connections</th><th className="r opt">Screen off</th><th className="r opt">Sent</th><th className="r">Findings</th><th className="opt">Last</th></tr></thead><tbody>{L.map(a => <tr key={a.pkg} data-k="" aria-selected={a.pkg === cur} onClick={() => setSel(a.pkg)}><td><button className="link" style={{color: 'inherit'}}>{a.name}</button><small>{a.name !== a.pkg && a.pkg} {a.version}</small></td><td className="r mono">{num(a.servers)}</td><td className="r mono">{num(a.connections)}</td><td className="r mono opt">{num(a.screen_off)}</td><td className="r mono opt">{size(a.out)}</td><td className={`r mono ${a.findings ? 'c-stop' : 'dim'}`}>{a.findings}</td><td className="opt dim">{date(a.last)}</td></tr>)}</tbody></table>
      : q.data && <Empty title={find ? 'No app matches' : 'No apps yet'}>{!find && 'App records are permanent. They arrive with the phone’s first batch.'}</Empty>}</div></div><div className="pan">{cur && <One pkg={cur} />}</div></div></>;
}
