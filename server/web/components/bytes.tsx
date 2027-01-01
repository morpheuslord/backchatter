'use client';
import {bytesOf} from '@/lib/ndef';
import {Icon, KV} from './ui';

/** What the pages for Bluetooth and NFC share: bytes, decoded fields, and what differs from the time before. */
export const unpack = (b64?: string | null) => { try { return bytesOf(b64 ?? ''); } catch { return new Uint8Array(); } };
const word = (v: any) => (v == null || v === '' ? 'nothing' : typeof v === 'boolean' ? (v ? 'Yes' : 'No') : typeof v === 'object' ? JSON.stringify(v) : String(v));
const flat = (v: any): Record<string, any> => (v && typeof v === 'object' && !Array.isArray(v) ? v : {});
export type Change = [string, any, any];
/** Name, old value and new value of every field that isn't the same in both. */
export const changed = (was: any, now: any): Change[] => { const a = flat(was), b = flat(now);
  return [...new Set([...Object.keys(b), ...Object.keys(a)])].filter(k => JSON.stringify(a[k] ?? null) !== JSON.stringify(b[k] ?? null)).map(k => [k, a[k], b[k]]); };
export const Fields = ({of}: {of: any}) => <KV of={Object.fromEntries(Object.entries(flat(of)).map(([k, v]) => [k, word(v)]))} />;
export const Changes = ({of}: {of: Change[]}) => <KV of={Object.fromEntries(of.map(([k, a, b]) => [k, <>{word(b)}<small className="sub">was {word(a)}</small></>]))} />;
export const Unknown = ({of}: {of: any}) => (Array.isArray(of) && of.length ? <div className="warn"><b><Icon n="lock" /> Encrypted or not understood</b>{of.map(word).join(', ')}</div> : null);
/** Bytes as hex and as text. Those that differ from `was` are marked. */
export function Raw({b, was}: {b: Uint8Array; was?: Uint8Array}) {
  const parts: [boolean, string][] = [];
  b.forEach((x, i) => { const on = !!was && was[i] !== x, h = x.toString(16).padStart(2, '0'), z = parts[parts.length - 1]; if (z && z[0] === on) z[1] += ` ${h}`; else parts.push([on, h]); });
  return <pre className="code">{parts.map(([on, t], i) => <span key={i}>{i > 0 && ' '}{on ? <mark>{t}</mark> : t}</span>)}{'\n'}<span className="dim">{[...b].map(x => (x > 31 && x < 127 ? String.fromCharCode(x) : '·')).join('')}</span></pre>;
}
