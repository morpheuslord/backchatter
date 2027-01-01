'use client';
import {useData} from '@/lib/api';
import {date, plural, time} from '@/lib/format';
import {Changes, changed, Fields, Raw, Unknown, unpack, type Change} from './bytes';
import {Icon, State} from './ui';

/** One read of an NFC tag, next to the other reads of the same tag. Older reads have only the contents and the number. */
const key = (r: any) => (r.kind === 'nfc.read' ? r.body.tag ?? r.body.uid : null) ?? null;
export const exact = (t: any) => `${date(t, {day: 'numeric', month: 'short', year: 'numeric'})}, ${time(t, true)}`;
export const tapName = (r: any): string => (r.kind === 'nfc.reader' ? r.body.title ?? 'NFC reader' : r.b.length || r.body.uid ? r.say : r.body.type ?? r.say);
/** Compares only what both reads have, so an older read doesn't make every new field look like a change. */
function differs(was: any, now: any): Change[] {
  const base = (b: any) => ({Number: b.uid, Chip: b.chip ?? b.type, Locked: b.locked, 'Not understood': b.unknown}), a = was.body, b = now.body;
  const d = [...changed(base(a), base(b)).filter(c => c[1] != null && c[2] != null), ...changed({Holds: was.say}, {Holds: now.say}), ...(a.fields && b.fields ? changed(a.fields, b.fields) : [])];
  return !d.length && was.body.ndef !== now.body.ndef ? [['Contents', `${was.b.length} bytes`, `${now.b.length} other bytes`]] : d;
}
export function Tap({y, reads, pick}: {y: any; reads: any[]; pick: (id: string) => void}) {
  const q = useData(y.steps ? `/records/${y.id}` : null), steps: any[] = q.data?.id === y.id && Array.isArray(q.data.body.steps) ? q.data.body.steps : [], k = key(y), mine = k == null ? [] : reads.filter(r => key(r) === k);
  const diff = mine.map((r, i) => (mine[i + 1] ? differs(mine[i + 1], r) : null)), i = mine.findIndex(r => r.id === y.id), d = diff[i], was = mine[i + 1];
  return <>{was && <><h3>Since the read before <span>{exact(was.at)}</span></h3>{d?.length ? <Changes of={d} /> : <p className="dim">Nothing changed.</p>}</>}
    {y.body.fields && Object.keys(y.body.fields).length > 0 && <><h3>Decoded</h3><Fields of={y.body.fields} /></>}<Unknown of={y.body.unknown} />
    {mine.length > 1 && <><h3>Reads of this tag <span>{mine.length}</span></h3><div style={{margin: '0 -18px'}}>{mine.slice(0, 100).map((r, n) => <button key={r.id} className="li" aria-pressed={r.id === y.id} onClick={() => pick(r.id)}><Icon n="nfc" /><span><b className="mono">{exact(r.at)}</b><small>{diff[n] == null ? 'First read' : diff[n]!.length ? `${diff[n]!.map(c => c[0]).join(', ')} changed` : 'Same as before'}</small></span></button>)}</div></>}
    {y.steps > 0 && <><h3>Exchange <span>{plural(y.steps, 'step')}</span></h3><State of={q} />{steps.map((s, n) => <div key={n} style={{padding: '10px 0', borderTop: '1px solid var(--line)'}}><div className="row n"><span className="mono dim">{n + 1}</span><b className="grow brk">{s.name || 'Step'}</b>{s.ms != null && <span className="mono dim">{s.ms} ms</span>}{s.ok != null && <span className={s.ok ? 'c-ok' : 'c-stop'}>{s.ok ? 'OK' : 'Failed'}</span>}</div>
      {(['sent', 'got'] as const).map(p => { const b = unpack(s[p]); return <div key={p} style={{marginTop: 6}}><small className="sub">{p === 'sent' ? 'Sent' : 'Answer'}{b.length ? `, ${plural(b.length, 'byte')}` : ''}</small>{b.length ? <Raw b={b} /> : <span className="dim">{p === 'sent' ? 'Nothing sent' : 'No answer'}</span>}</div>; })}</div>)}</>}</>;
}
