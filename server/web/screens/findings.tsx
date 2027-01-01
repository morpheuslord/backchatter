'use client';
import {useEffect, useState} from 'react';
import {api, qs, useData} from '@/lib/api';
import {appName, when} from '@/lib/format';
import {AddTo, attempt, Chips, Empty, Head, Icon, KV, SEV, State, To} from '@/components/ui';
import {AREAS, kindOf, titleOf} from '@/components/record';
import {useRef_, useShell} from '@/components/shell';

const ST: Record<string, string> = {suggested: 'Suggested', open: 'Open', accepted: 'Accepted', fixed: 'Fixed'};

export function FindingPanel({f, changed}: {f: any; changed: () => void}) {
  const set = async (state: string, done?: string) => { if (await attempt(() => api(`/findings/${f.id}`, {method: 'PATCH', body: {state}}), done)) changed(); };
  return <div className="pad"><h2><Icon n={SEV[f.severity][1]} c={`c-${f.severity}`} /> {f.title}</h2><p className="dim" style={{marginTop: 4}}>{f.app && <><To page="apps" r={f.app}>{appName(f.app)}</To>, </>}{when(f.at)}</p>
    {f.state === 'suggested' ? <div className="warn"><b><Icon n="bot" /> Suggested by a model</b><span className="mono">{f.model}</span> found this. Look at the evidence first.<div className="row" style={{marginTop: 10}}><button className="btn" onClick={() => set('open', 'Kept.')}>Keep it</button><button className="btn o" onClick={() => set('dismissed', 'Dismissed.')}>Dismiss</button></div></div>
      : <div className="row" style={{marginTop: 12}}><Chips items={[['open', 'Open'], ['accepted', 'Accepted'], ['fixed', 'Fixed']]} on={f.state} set={set} /></div>}
    {f.detail && <p style={{marginTop: 12}}>{f.detail}</p>}<h3>Facts</h3><KV of={{...Object.fromEntries(Object.entries(f.facts).map(([k, v]) => [k, String(v)])), Server: f.target && <To page="traffic" r={f.target}>{f.target}</To>, Severity: SEV[f.severity][0], Area: f.area && (AREAS[f.area] ?? f.area),
      'Found by': f.by === 'you' ? 'You' : f.by === 'ai' ? <><span className="mono">{f.model ?? 'A model'}</span>{f.state !== 'suggested' && ', kept by you'}</> : f.tool ?? 'A check on the phone'}} />
    <h3>Evidence</h3>{(f.proof ?? []).map((r: any) => <div key={r.id} className="row n" style={{padding: '6px 0', borderTop: '1px solid var(--line)'}}><Icon n="link" c="c-read" /><span><To page={['flow', 'http'].includes(r.kind) ? 'traffic' : kindOf(r.kind)[2]} r={r.id}>{titleOf(r)}</To><small className="sub">{kindOf(r.kind)[0]}, {when(r.at)}</small></span></div>)}{!f.proof?.length && <p className="dim">{f.evidence.length ? 'The records it points to are no longer stored.' : 'None attached.'}</p>}
    {f.run && <p style={{marginTop: 8}}><To page="analysis" r={f.run}>The analysis that found it</To></p>}{f.next && <><h3>What to do</h3><p>{f.next}</p></>}
    {f.state !== 'suggested' && <div style={{marginTop: 16}}><AddTo of={{ref_kind: 'finding', ref: f.id, title: f.title}} /></div>}</div>;
}
export default function Findings() {
  const s = useShell(), ref = useRef_(), q = useData<any[]>(`/findings${qs({device: s.device})}`), [st, setSt] = useState('all'), [sel, setSel] = useState<string | null>(null);
  useEffect(() => { if (ref) setSel(ref); }, [ref]);
  const A = q.data ?? [], L = A.filter(f => st === 'all' || f.state === st), f = L.find(x => x.id === sel) ?? L[0];
  return <><Head title="Findings"><Chips items={[['all', 'All', A.length], ...Object.entries(ST).map(([k, v]) => [k, v, A.filter(f => f.state === k).length] as any)]} on={st} set={setSt} /></Head><State of={q} />
    <div className="split"><div className="scroll wide">{L.length ? <table><thead><tr><th>Finding</th><th className="opt">App</th><th className="opt">Area</th><th className="opt">Found by</th><th>State</th></tr></thead><tbody>{L.map(x => <tr key={x.id} data-k="" aria-selected={x === f} onClick={() => setSel(x.id)}>
      <td><div style={{display: 'flex', gap: 10}}><Icon n={SEV[x.severity][1]} c={['accepted', 'fixed'].includes(x.state) ? 'dim' : `c-${x.severity}`} /><button className="link" style={{color: 'inherit'}}>{x.title}</button></div></td><td className="opt">{appName(x.app)}</td><td className="opt">{AREAS[x.area] ?? x.area}</td><td className="opt dim">{{ai: 'AI', you: 'You'}[x.by as string] ?? 'Check'}</td><td><span className={x.state === 'suggested' ? 'tag' : x.state === 'open' ? '' : 'dim'}>{ST[x.state]}</span></td></tr>)}</tbody></table>
      : q.data && <Empty title={st === 'all' ? 'No findings yet' : 'None in this state'}>{st === 'all' && 'Checks on the phone, analyses here and your own notes end up in this list.'}</Empty>}</div><div className="pan">{f && <FindingPanel key={f.id} f={f} changed={q.reload} />}</div></div></>;
}
