'use client';
import {useEffect, useState} from 'react';
import {api, qs, useData, useLive} from '@/lib/api';
import {appName, num, period, size, stamp, truthy, when} from '@/lib/format';
import {AddTo, attempt, Chips, Empty, Head, Icon, KV, State, To} from '@/components/ui';
import {OpenNow, OpenPanel, savePcap, useOpen} from '@/components/packets';
import {ImportKeys, States} from '@/components/keys';
import {RecordPanel, titleOf} from '@/components/record';
import {Track} from '@/components/track';
import {useRef_, useShell} from '@/components/shell';

export function Server({host}: {host: string}) {
  const q = useData(`/servers/${encodeURIComponent(host)}`), d = q.data;
  if (!d) return <State of={q} />;
  return <div className="pad"><h2 className="brk">{host}</h2>{d.info && <><h3>Server</h3><KV of={Object.fromEntries(Object.entries(d.info.body).filter(([k]) => k !== 'host').map(([k, v]) => [k, String(v)]))} /></>}
    <Track what="server" id={host} />
    <h3>Apps that contact it</h3>{d.apps.map((a: any) => <div key={a.app} className="row n" style={{padding: '6px 0', borderTop: '1px solid var(--line)'}}><span className="grow"><To page="apps" r={a.app}>{appName(a.app)}</To><small className="sub">{period(a.first, a.last)}</small></span><span className="mono">{num(a.n)}</span></div>)}{!d.apps.length && <p className="dim">None recorded.</p>}
    {d.endpoints.length > 0 && <><h3>Endpoints</h3>{d.endpoints.map((e: any, i: number) => <div key={i} className="row n" style={{padding: '5px 0', borderTop: '1px solid var(--line)'}}><span className="mono grow brk"><b>{e.method}</b> {e.path}</span><span className="mono dim">{num(e.n)}</span></div>)}</>}
    {d.certs.length > 0 && <><h3>Certificates</h3>{d.certs.map((c: any) => <div key={c.id} style={{padding: '6px 0', borderTop: '1px solid var(--line)'}}>{c.body.issuer ?? c.body.subject}<small className="sub">{stamp(c.at)}</small></div>)}</>}
    <div style={{marginTop: 16}}><AddTo of={{ref_kind: 'server', ref: host, title: host}} /></div></div>;
}
const F = [['all', 'All'], ['http', 'Readable'], ['tracker', 'Trackers'], ['off', 'Screen off'], ['open', 'Open now'], ['keys', 'Decryption']];

const LISTS = ['open', 'keys'];  // these have their own rows

export default function Traffic() {
  const s = useShell(), ref = useRef_(), open = useOpen(s.device), [q, setQ] = useState(''), [find, setFind] = useState(''), [f, setF] = useState('all'), [host, setHost] = useState<string | null>(null), [day, setDay] = useState(''), [sel, setSel] = useState<string | null>(null), [more, setMore] = useState<{rows: any[]; next: string | null} | null>(null), [fresh, setFresh] = useState(0), [imp, setImp] = useState(false), [come, setCome] = useState(0), [row, setRow] = useState<any>(null);
  useEffect(() => { if (ref) /^[0-9a-f]{8}-[0-9a-f-]{27}$/.test(ref) ? setSel(ref) : (setHost(ref), setSel(null)); }, [ref]);
  useEffect(() => { const t = setTimeout(() => setFind(q), 250); return () => clearTimeout(t); }, [q]);
  const since = day && new Date(day + 'T00:00').toISOString(), until = day && new Date(+new Date(day + 'T00:00') + 864e5).toISOString();
  const path = `/records${qs({kind: f === 'http' ? 'http' : 'flow,http', tracker: f === 'tracker' ? true : null, device: s.device, host, q: f === 'off' ? null : find, since, until, limit: f === 'off' ? 1000 : 200})}`;
  const list = useData<{records: any[]; next: string | null}>(path);
  useEffect(() => { setMore(null); setFresh(0); }, [list.data]);
  useLive(m => { if (m.type === 'records' && !day && m.records.some((r: any) => r.kind === 'flow' || r.kind === 'http')) setFresh(n => n + m.stored); });
  let rows = [...(list.data?.records ?? []), ...(more?.rows ?? [])];
  if (f === 'off') rows = rows.filter(r => r.body.screen === false && (!find || titleOf(r).toLowerCase().includes(find.toLowerCase()) || r.app?.includes(find)));
  const next = more ? more.next : list.data?.next;
  return <><Head title="Traffic" right={<><button className="btn o" onClick={() => setImp(true)}><Icon n="key-round" /> Import key log</button>{day && !LISTS.includes(f) ? <button className="btn o" onClick={() => savePcap({since, until, device: s.device})}><Icon n="download" /> This day’s packets</button> : fresh > 0 && !LISTS.includes(f) && <button className="btn o" onClick={list.reload}>Show new traffic</button>}</>}><Chips items={F.map(([k, l]) => [k, l, k === 'open' && open.length ? open.length : null]) as any} on={f} set={setF} /></Head>
    <div className="split"><div className="mn">{f === 'open' ? <OpenNow list={open} sel={sel} set={setSel} /> : f === 'keys' ? <States key={come} sel={sel} set={x => { setSel(x.id); setRow(x); }} /> : <><div className="pad row" style={{paddingBottom: 10, paddingTop: 10, borderBottom: '1px solid var(--line)'}}><input className="fd" style={{flex: 1, minWidth: 180}} placeholder="App, server or path" aria-label="Filter traffic" value={q} onChange={e => setQ(e.target.value)} /><input className="fd" type="date" style={{width: 'auto'}} aria-label="Day" value={day} onChange={e => setDay(e.target.value)} />
      {host && <button className="btn o" onClick={() => { setHost(null); setSel(null); }}><span className="mono">{host}</span><Icon n="x" /></button>}</div><State of={list} />
      <div className="scroll wide">{rows.length > 0 ? <table><thead><tr><th>Time</th><th className="opt">App</th><th>Address</th><th className="r opt">Answer</th><th className="r">Sent</th><th className="r">Received</th></tr></thead><tbody>{rows.map(r => <tr key={r.id} data-k="" aria-selected={sel === r.id} onClick={() => setSel(r.id)}>
        <td className="mono tm">{stamp(r.at)}</td><td className="opt">{appName(r.app)}</td><td className="mono brk"><button className="link" style={{fontWeight: 400, color: 'inherit'}}>{r.body.method && <b>{r.body.method} </b>}{r.host ?? r.body.ip ?? 'No name'}<span className="dim">{r.body.path}</span></button>{truthy(r.body.tracker) && <> <span className="tag c-leak">tracker</span></>}{r.sealed && <> <Icon n="lock" c="dim" /></>}</td><td className="r mono opt">{r.body.status}</td><td className="r mono">{r.body.out != null && size(r.body.out)}</td><td className="r mono">{r.body.in != null && size(r.body.in)}</td></tr>)}</tbody></table>
        : list.data && <Empty title={find || day || host || f !== 'all' ? 'Nothing matches' : 'No traffic yet'}>{find || day || host || f !== 'all' ? 'Clear the search, the day or the filter.' : 'Turn on network activity in the app. Connections arrive with the next batch.'}</Empty>}
        {next && <div className="pad"><button className="btn o" onClick={() => attempt(async () => { const r = await api(`${path}&before=${next}`); setMore({rows: [...(more?.rows ?? []), ...r.records], next: r.next}); })}>Show older</button></div>}</div></>}</div>
      <div className="pan">{sel && open.some(x => x.id === sel) ? <OpenPanel key={sel} f={open.find(x => x.id === sel)} /> : sel && row?.id === sel && !row.recorded ? <OpenPanel key={sel} f={row} /> : sel ? <RecordPanel id={sel} back={host ? () => setSel(null) : undefined} /> : host ? <Server host={host} /> : <div className="pad dim">Choose a connection to see it.</div>}</div></div>{imp && <ImportKeys close={n => { setImp(false); if (n) setCome(come + 1); }} />}</>;
}
