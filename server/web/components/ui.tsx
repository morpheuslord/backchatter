'use client';
import {createElement, useEffect, useRef, useState, type ReactNode} from 'react';
import * as L from 'lucide-react';
import Link from 'next/link';
import {api, useData} from '@/lib/api';

const ICONS: Record<string, any> = {
  house: L.House, activity: L.Activity, 'list-checks': L.ListChecks, folder: L.Folder, bot: L.Bot, history: L.History, 'arrow-left-right': L.ArrowLeftRight,
  package: L.Package, calendar: L.CalendarDays, wifi: L.Wifi, 'wifi-off': L.WifiOff, 'radio-tower': L.RadioTower, satellite: L.Satellite, 'audio-lines': L.AudioLines,
  nfc: L.Nfc, eraser: L.Eraser, smartphone: L.Smartphone, 'key-round': L.KeyRound, search: L.Search, 'sun-moon': L.SunMoon, 'log-out': L.LogOut, menu: L.Menu,
  'chevron-right': L.ChevronRight, 'chevron-down': L.ChevronDown, 'chevron-up': L.ChevronUp, 'triangle-alert': L.TriangleAlert, 'circle-help': L.CircleQuestionMark,
  eye: L.Eye, check: L.Check, x: L.X, plus: L.Plus, 'folder-plus': L.FolderPlus, lock: L.Lock, 'lock-open': L.LockOpen, fingerprint: L.Fingerprint, 'file-x': L.FileX,
  bell: L.Bell, 'scan-search': L.ScanSearch, 'arrow-left': L.ArrowLeft, flag: L.Flag, timer: L.Timer, square: L.Square, play: L.Play, pause: L.Pause, link: L.Link2,
  globe: L.Globe, cloud: L.Cloud, server: L.Server, loader: L.LoaderCircle, download: L.Download, send: L.Send, pencil: L.Pencil, type: L.Type, 'layout-grid': L.LayoutGrid,
  contact: L.Contact, usb: L.Usb, monitor: L.Monitor, 'house-wifi': L.HouseWifi, minus: L.Minus, bookmark: L.Bookmark, clapperboard: L.Clapperboard, printer: L.Printer,
  'file-text': L.FileText, 'file-archive': L.FileArchive, braces: L.Braces, database: L.Database, radio: L.Radio, trash: L.Trash2, 'square-arrow-out-up-right': L.SquareArrowOutUpRight,
  cpu: L.Cpu, 'circle-check': L.CircleCheck, unplug: L.Unplug, unlock: L.LockOpen, 'file-up': L.FileUp, 'trash-2': L.Trash2,
};
export const Icon = ({n, c = ''}: {n: string; c?: string}) => <span className={`i ${c}`} aria-hidden="true">{createElement(ICONS[n] ?? L.Circle)}</span>;

export const Head = ({title, sub, children, right}: {title: string; sub?: ReactNode; children?: ReactNode; right?: ReactNode}) =>
  <div className="hd"><h1>{title}</h1>{children}{sub && <span className="dim">{sub}</span>}{right && <><span className="grow" /><div className="row">{right}</div></>}</div>;

type Item = [string, ReactNode, (number | null)?, boolean?];
export const Tabs = ({items, on, set}: {items: Item[]; on: string; set: (k: any) => void}) =>
  <div className="lk"><div className="tabs">{items.map(([k, l, n, y]) => <button key={k} aria-pressed={on === k} onClick={() => set(k)}>{l}{n != null && <i className={y && n ? 'y' : ''}>{n}</i>}</button>)}</div></div>;
export const Chips = ({items, on, set}: {items: Item[]; on: string | string[] | Set<string>; set: (k: any) => void}) =>
  <div className="chips">{items.map(([k, l, n]) => <button key={k} aria-pressed={typeof on === 'string' ? on === k : Array.isArray(on) ? on.includes(k) : on.has(k)} onClick={() => set(k)}>{l}{n != null && <i>{n}</i>}</button>)}</div>;
export const KV = ({of}: {of: Record<string, ReactNode>}) =>
  <div className="kv">{Object.entries(of).filter(([, v]) => v != null && v !== '' && v !== false).flatMap(([k, v]) => [<span key={k}>{k}</span>, <span key={k + '='} className="brk">{v}</span>])}</div>;
export const Toggle = ({on, set, label, locked}: {on: boolean; set: (v: boolean) => void; label: string; locked?: boolean}) =>
  <button type="button" className="tg" role="switch" aria-checked={on} aria-label={label} aria-disabled={locked} onClick={() => set(!on)} />;
export const Strip = ({v, w = 180, h = 22, mark, label}: {v: number[]; w?: number; h?: number; mark?: (i: number) => string | undefined; label?: string}) => {
  const b = w / v.length, max = Math.max(...v, 1);
  return <svg viewBox={`0 0 ${w} ${h}`} width="100%" height={h} preserveAspectRatio="none" role={label ? 'img' : undefined} aria-label={label} aria-hidden={label ? undefined : true}>
    {v.map((x, i) => x ? <rect key={i} x={i * b} y={h - Math.max(1.5, x / max * h)} width={Math.max(.8, b - (b > 3 ? 1 : .6))} height={Math.max(1.5, x / max * h)} fill={mark?.(i) || 'var(--ink)'} /> : null)}</svg>;
};
export const Empty = ({title, children, act}: {title: string; children?: ReactNode; act?: ReactNode}) =>
  <div className="empty"><h2>{title}</h2>{children && <p>{children}</p>}{act}</div>;
/** One line for loading and failing. Renders nothing once there is data. */
export const State = ({of, what}: {of: {data: any; error: string; busy: boolean; reload: () => void}; what?: string}) =>
  of.error ? <Empty title={what ?? 'This didn’t load'} act={<button className="btn o" onClick={of.reload}>Try again</button>}>{of.error}</Empty> : of.busy && !of.data ? <div className="load" role="status" aria-label="Loading" /> : null;
export const go = (page: string, ref?: any) => `/${page}${ref != null && ref !== '' ? `?ref=${encodeURIComponent(ref)}` : ''}`;
export const To = ({page, r, children, className = 'link'}: {page: string; r?: any; children: ReactNode; className?: string}) => <Link className={className} href={go(page, r)}>{children}</Link>;

export function Dialog({title, children, close, wide}: {title: string; children: ReactNode; close: () => void; wide?: boolean}) {
  const r = useRef<HTMLDialogElement>(null);
  useEffect(() => { r.current?.showModal(); }, []);
  return <dialog ref={r} aria-label={title} style={wide ? {width: 'min(620px,calc(100vw - 32px))'} : undefined} onCancel={e => { e.preventDefault(); close(); }}><h2>{title}</h2>{children}</dialog>;
}
export function snack(t: string) {
  document.querySelector('.snack')?.remove();
  const d = document.createElement('div');
  d.className = 'snack'; d.setAttribute('role', 'status'); d.textContent = t;
  document.body.append(d);
  d.popover = 'manual'; d.showPopover();  // above any open dialog, and it outlives one that closes
  setTimeout(() => d.remove(), 3600);
}
/** Runs something and says how it went. */
export const attempt = async (f: () => Promise<any>, done?: string) => {
  try { const v = await f(); if (done && v !== false) snack(done); return v ?? true; } catch (e: any) { if (e.message !== 'Cancelled.') snack(e.message); return undefined; }
};
export type Ref = {ref_kind: 'record' | 'finding' | 'app' | 'server' | 'run'; ref: string; title: string};
export function AddTo({of, label = 'Add to collection'}: {of: Ref; label?: string}) {
  const [open, set] = useState(false);
  return <><button className="btn o" onClick={() => set(true)}><Icon n="folder-plus" /> {label}</button>{open && <Pick of={of} close={() => set(false)} />}</>;
}
function Pick({of, close}: {of: Ref; close: () => void}) {
  const c = useData<any[]>('/collections'), [name, set] = useState(''), [note, setNote] = useState('');
  const put = async (id: string) => { if (await attempt(() => api(`/collections/${id}/items`, {method: 'POST', body: {...of, note}}), 'Added. It is now kept past its cleaning date.')) close(); };
  return <Dialog title="Add to a collection" close={close}><p className="dim brk">{of.title}</p>
    <input className="fd" style={{marginTop: 12}} placeholder="Note (optional)" aria-label="Note" value={note} onChange={e => setNote(e.target.value)} />
    <div style={{margin: '10px -22px 0', maxHeight: 260, overflow: 'auto', borderTop: '1px solid var(--line)'}}>{c.data?.map(x => <button key={x.id} className="li" onClick={() => put(x.id)}><Icon n="folder" /><span><b>{x.name}</b><small>{x.items} items</small></span></button>)}</div>
    <form className="row n" style={{marginTop: 14}} onSubmit={async e => { e.preventDefault(); if (!name.trim()) return; const r = await attempt(() => api('/collections', {method: 'POST', body: {name: name.trim()}})); if (r) put(r.id); }}>
      <input className="fd" placeholder="New collection" aria-label="New collection name" value={name} onChange={e => set(e.target.value)} /><button className="btn">Make</button><button type="button" className="btn o" onClick={close}>Cancel</button></form></Dialog>;
}
export const SEV: Record<string, [string, string]> = {stop: ['Problem', 'triangle-alert'], leak: ['Personal data or tracker', 'eye'], wait: ['Check this', 'circle-help'], ok: ['Fine', 'circle-check']};
