'use client';
import Link from 'next/link';
import {qs, useData, useLive} from '@/lib/api';
import {ago, date, DAY, keep, num, plural, size, way} from '@/lib/format';
import {Empty, go, Head, Icon, State, Strip} from '@/components/ui';
import {useShell} from '@/components/shell';

export const GROUP: Record<string, [string, string]> = {'Network connections': ['arrow-left-right', 'traffic'], 'Decrypted requests': ['lock-open', 'traffic'], 'App records': ['package', 'apps'], Towers: ['radio-tower', 'towers'], Satellites: ['satellite', 'satellites'],
  'Wi-Fi networks': ['wifi', 'wifi'], 'NFC reads': ['nfc', 'nfc'], 'Radio recordings': ['audio-lines', 'radio'], 'Capture sequences': ['clapperboard', 'live'], 'Tool runs and timeline': ['scan-search', 'timeline'], Alerts: ['bell', 'timeline']};
const JOB: Record<string, [string, string, string]> = {cleaning: ['eraser', 'Cleaning', 'cleaning'], backup: ['database', 'Backup', 'access'], orbits: ['satellite', 'Satellite orbits', 'satellites'], 'bluetooth cleaning': ['bluetooth', 'Bluetooth cleaning', 'cleaning']};
let last = 0;

export default function Overview() {
  const s = useShell(), q = useData(`/overview${qs({device: s.device})}`), d = q.data;
  useLive(m => { if (m.type === 'records' && Date.now() - last > 5000) { last = Date.now(); q.reload(); } });
  if (!d) return <><Head title="Overview" /><State of={q} /></>;
  const top = [...d.groups].sort((a, b) => b.bytes - a.bytes), all = d.database + d.files, used = d.disk.total - d.disk.free, O = [1, .68, .45, .28];
  return <><Head title="Overview" sub={d.since && `Collecting since ${date(d.since, {day: 'numeric', month: 'long', year: 'numeric'})}`} />
    <div className="split"><div className="scroll">
      {!s.devices.length && <Empty title="Pair your phone" act={<Link className="btn" href="/devices"><Icon n="plus" /> Pair a phone</Link>}>The server is ready. Everything the phone collects appears here once it is paired.</Empty>}
      {d.needs.length > 0 && <><div className="pad" style={{paddingBottom: 4}}><div className="h3 f">Needs you</div></div>{d.needs.map((n: any, i: number) => <Link key={i} className="li" href={go(n.page, n.ref)}><Icon n={n.icon} c={`c-${n.level}`} /><span><b>{n.title}</b><small className="brk">{n.detail}</small></span><Icon n="chevron-right" c="dim" /></Link>)}</>}
      {d.groups.length > 0 && <><div className="pad" style={{padding: '20px 18px 2px'}}><div className="h3" style={{margin: 0}}>Collected <span>one bar a day, 90 days</span></div></div>
        <div className="wide"><table><thead><tr><th>Kind</th><th style={{width: '42%'}}>{date(Date.now() - 89 * DAY)} to today</th><th className="r">Records</th><th className="r opt">Size</th><th className="opt">Kept</th></tr></thead><tbody>
          {d.groups.map((g: any) => <tr key={g.name}><td style={{whiteSpace: 'nowrap'}}><Icon n={GROUP[g.name][0]} />&ensp;<Link href={go(GROUP[g.name][1])} style={{color: 'inherit', textDecoration: 'none'}}><b>{g.name}</b></Link></td><td style={{minWidth: 130}}><Strip v={g.days} w={360} h={26} label={`${g.name}, 90 days`} /></td><td className="r mono">{num(g.records)}</td><td className="r mono opt">{size(g.bytes)}</td><td className="opt dim">{keep(g.keep)}</td></tr>)}</tbody></table></div></>}
      {s.devices.length > 0 && !d.groups.length && <Empty title="Nothing collected yet">The first records appear within a minute of the phone sending them.</Empty>}</div>
      <div className="pan"><div className="pad"><h3 className="f">Disk <span>{size(d.disk.free)} free of {size(d.disk.total)}</span></h3>
        <div style={{height: 10, background: 'var(--p2)', borderRadius: 3, overflow: 'hidden', margin: '8px 0 12px'}} data-tip={`${size(used)} in use on this disk`}><div style={{height: '100%', width: `${used / d.disk.total * 100}%`, background: d.disk.free < d.disk.total * .1 ? 'var(--stop)' : 'var(--ink)'}} /></div>
        <div className="row"><span className="grow">Backchatter</span><span className="mono">{size(all)}</span></div>{[['Files', d.files], ...top.slice(0, 3).map(g => [g.name, g.bytes])].map(([n, b], i) => <div key={n} className="row" style={{padding: '3px 0'}}><span style={{width: 10, height: 10, background: 'var(--ink)', opacity: O[i]}} /><span className="grow dim">{n}</span><span className="mono dim">{size(b)}</span></div>)}
        <h3>Latest</h3><div style={{margin: '0 -18px'}}>{d.latest.map((b: any, i: number) => <Link key={i} className="li" href="/devices"><Icon n="arrow-left-right" /><span><b>{plural(b.stored, 'record')} stored</b><small>{b.device}, {way(b.route).toLowerCase()}, {ago(b.at)}{b.refused > 0 && `, ${b.refused} refused`}</small></span></Link>)}
          {d.jobs.map((j: any) => { const J = JOB[j.name] ?? ['timer', j.name, 'overview']; return <Link key={j.name} className="li" href={go(J[2])}><Icon n={J[0]} c={j.ok ? '' : 'c-stop'} /><span><b>{J[1]}</b><small className="brk">{j.note ? `${j.note}, ` : ''}{ago(j.last)}</small></span></Link>; })}</div>{!d.latest.length && !d.jobs.length && <p className="dim">Nothing yet.</p>}
      </div></div></div></>;
}
