// NFC tag contents (NDEF), byte by byte. Each byte carries a word on what it is for.
export type B = [number, string];
const enc = new TextEncoder(), dec = new TextDecoder();
const PRE = ['', 'http://www.', 'https://www.', 'http://', 'https://', 'tel:', 'mailto:'];
const txt = (t: string, n: string): B[] => [...enc.encode(t)].map(b => [b, n]);
const rec = (tnf: number, type: string, pay: B[]): B[] => {
  const t = enc.encode(type), short = pay.length < 256;
  return [[0xc0 | (short ? 0x10 : 0) | tnf, 'Flags: only record'], [t.length, `Type length ${t.length}`], ...(short ? [[pay.length, `Content length ${pay.length}`] as B] : [24, 16, 8, 0].map(s => [(pay.length >>> s) & 255, `Content length ${pay.length}`] as B)), ...[...t].map(b => [b, `Type “${type}”`] as B), ...pay];
};
type V = Record<string, string>;
type Kind = {n: string; ic: string; f: [string, string, string][]; warn?: string; mk: (v: V) => B[]; say: (v: V) => string};
export const KINDS: Record<string, Kind> = {
  link: {n: 'Link', ic: 'link', f: [['u', 'Address', 'https://']], say: v => v.u, mk: v => { let i = 0; PRE.forEach((p, k) => { if (k && v.u.startsWith(p) && p.length > PRE[i].length) i = k; }); return rec(1, 'U', [[i, `Shortcut for “${PRE[i] || 'nothing'}”`], ...txt(v.u.slice(PRE[i].length), 'Address')]); }},
  text: {n: 'Text', ic: 'type', f: [['t', 'Text', '']], say: v => v.t, mk: v => rec(1, 'T', [[2, 'UTF-8, language has 2 letters'], ...txt('en', 'Language'), ...txt(v.t, 'Text')])},
  wifi: {n: 'Wi-Fi', ic: 'wifi', f: [['s', 'Network', ''], ['p', 'Password', '']], warn: 'Anyone who touches the tag can read this password. Use a guest network.', say: v => v.s, mk: v => {
    const a = (id: number, d: B[], n: string): B[] => [[id >> 8, n], [id & 255, n], [d.length >> 8, n + ' length'], [d.length & 255, n + ' length'], ...d], r = (x: number[], n: string) => x.map(b => [b, n] as B), open = !v.p;
    return rec(2, 'application/vnd.wfa.wsc', a(0x100e, [...a(0x1026, r([1], 'Network index'), 'Network index'), ...a(0x1045, txt(v.s, 'Network name'), 'Network name'), ...a(0x1003, r([0, open ? 1 : 0x20], open ? 'Security: open' : 'Security: WPA2'), 'Security'), ...a(0x100f, r([0, open ? 1 : 8], open ? 'Encryption: none' : 'Encryption: AES'), 'Encryption'), ...a(0x1027, txt(v.p, 'Password'), 'Password'), ...a(0x1020, r([255, 255, 255, 255, 255, 255], 'Any hardware address'), 'Hardware address')], 'Wi-Fi credential')); }},
  app: {n: 'Open an app', ic: 'layout-grid', f: [['a', 'Package name', 'com.example.app']], say: v => v.a, mk: v => rec(4, 'android.com:pkg', txt(v.a, 'Package name'))},
  card: {n: 'Contact', ic: 'contact', f: [['n', 'Name', ''], ['m', 'Email', ''], ['p', 'Phone', '']], say: v => v.n, mk: v => rec(2, 'text/vcard', txt(['BEGIN:VCARD', 'VERSION:3.0', `FN:${v.n}`, v.p && `TEL:${v.p}`, v.m && `EMAIL:${v.m}`, 'END:VCARD'].filter(Boolean).join('\r\n'), 'Contact card'))},
};
export const bytesOf = (b64: string) => Uint8Array.from(atob(b64), c => c.charCodeAt(0));
export const b64 = (b: B[] | Uint8Array) => { let s = ''; for (const x of b as any) s += String.fromCharCode(Array.isArray(x) ? x[0] : x); return btoa(s); };
/** On the tag there is also a type, a length and an end mark. */
export const onTag = (n: number) => n + (n > 254 ? 5 : 3);

type Rec = {tnf: number; type: string; pay: Uint8Array};
function records(b: Uint8Array): Rec[] {
  const out: Rec[] = [], d = new DataView(b.buffer, b.byteOffset, b.byteLength);
  for (let p = 0; p + 2 < b.length && out.length < 32;) {
    const h = b[p], tl = b[p + 1], short = h & 16, pl = short ? b[p + 2] : d.getUint32(p + 2), il = h & 8 ? b[p + (short ? 3 : 6)] : 0;
    let q = p + (short ? 3 : 6) + (h & 8 ? 1 : 0);
    if (q + tl + il + pl > b.length) throw new Error('cut short');
    const type = dec.decode(b.subarray(q, q + tl)); q += tl + il;
    out.push({tnf: h & 7, type, pay: b.subarray(q, q + pl)}); p = q + pl;
    if (h & 64) break;
  }
  return out;
}
/** What a message says, as one of the kinds above, or null when it is something else. */
export function read(b: Uint8Array): {k: string | null; v: V; say: string} {
  if (!b.length) return {k: null, v: {}, say: 'Empty'};
  try {
    const all = records(b), r = all[0], t = (x: Uint8Array) => dec.decode(x), one = (k: string, v: V) => ({k, v, say: KINDS[k].say(v) + (all.length > 1 ? `, and ${all.length - 1} more` : '')});
    if (!r || !r.tnf) return {k: null, v: {}, say: 'Empty'};
    if (r.tnf === 1 && r.type === 'U') return one('link', {u: (PRE[r.pay[0]] ?? '') + t(r.pay.subarray(1))});
    if (r.tnf === 1 && r.type === 'T') { const l = r.pay[0] & 63; return one('text', {t: new TextDecoder(r.pay[0] & 128 ? 'utf-16be' : 'utf-8').decode(r.pay.subarray(1 + l))}); }
    if (r.type === 'android.com:pkg') return one('app', {a: t(r.pay)});
    if (r.type === 'text/vcard') { const c = t(r.pay), g = (k: string) => new RegExp(`^${k}[^:\\r\\n]*:(.*)$`, 'm').exec(c)?.[1].trim() ?? ''; return one('card', {n: g('FN'), m: g('EMAIL'), p: g('TEL')}); }
    if (r.type === 'application/vnd.wfa.wsc') { const v: V = {s: '', p: ''}, go = (x: Uint8Array) => { for (let i = 0; i + 4 <= x.length;) { const id = (x[i] << 8) | x[i + 1], n = (x[i + 2] << 8) | x[i + 3], y = x.subarray(i + 4, i + 4 + n); if (id === 0x100e) go(y); if (id === 0x1045) v.s = t(y); if (id === 0x1027) v.p = t(y); i += 4 + n; } }; go(r.pay); return one('wifi', v); }
    return {k: null, v: {}, say: `${r.type || 'Unknown type'}, ${r.pay.length} bytes`};
  } catch { return {k: null, v: {}, say: 'Damaged message'}; }
}
/** Rebuilds the notes when the bytes are ones we could have made, else plain bytes. */
export function notes(b: Uint8Array): B[] {
  const r = read(b);
  if (r.k) { try { const m = KINDS[r.k].mk(r.v); if (m.length === b.length && m.every((x, i) => x[0] === b[i])) return m; } catch {} }
  return [...b].map((x, i) => [x, `Byte ${i + 1}`]);
}
// Web NFC, which only Chrome on Android has
export const webNfc = () => typeof window !== 'undefined' && 'NDEFReader' in window;
export async function webWrite(k: string, v: V, raw: Uint8Array, lock: boolean, signal: AbortSignal) {
  const r = new (window as any).NDEFReader(), R = records(raw);
  const records_ = R.map(x => x.tnf === 1 && x.type === 'U' ? {recordType: 'url', data: (PRE[x.pay[0]] ?? '') + dec.decode(x.pay.subarray(1))} : x.tnf === 1 && x.type === 'T' ? {recordType: 'text', lang: 'en', data: read(raw).v.t} : x.tnf === 2 ? {recordType: 'mime', mediaType: x.type, data: x.pay} : {recordType: x.type, data: x.pay});
  await r.write({records: records_}, {signal});
  if (lock) await r.makeReadOnly({signal});
}
export function webRead(signal: AbortSignal): Promise<{uid: string; ndef: string}> {
  return new Promise((ok, no) => {
    const r = new (window as any).NDEFReader();
    signal.addEventListener('abort', () => no(new Error('Cancelled.')));
    r.onreadingerror = () => no(new Error('The tag could not be read. Hold it still.'));
    r.onreading = (e: any) => ok({uid: e.serialNumber, ndef: b64(pack(e.message.records))});
    r.scan({signal}).catch(no);
  });
}
function pack(rs: any[]): Uint8Array {
  const out: number[] = [];
  rs.forEach((r, i) => {
    const d = r.data ? new Uint8Array(r.data.buffer, r.data.byteOffset, r.data.byteLength) : new Uint8Array();
    let tnf = 4, type = r.recordType as string, pay = [...d];
    if (type === 'empty') { tnf = 0; type = ''; } else if (type === 'url') { const u = dec.decode(d); tnf = 1; type = 'U'; let k = 0; PRE.forEach((p, j) => { if (j && u.startsWith(p) && p.length > PRE[k].length) k = j; }); pay = [k, ...enc.encode(u.slice(PRE[k].length))]; }
    else if (type === 'text') { const l = enc.encode(r.lang || 'en'); tnf = 1; type = 'T'; pay = [(r.encoding?.startsWith('utf-16') ? 128 : 0) | l.length, ...l, ...d]; } else if (type === 'mime') { tnf = 2; type = r.mediaType; } else if (type === 'absolute-url') { tnf = 3; type = r.data ? dec.decode(d) : ''; pay = []; } else if (type === 'smart-poster') { tnf = 1; type = 'Sp'; } else if (type === 'unknown') { tnf = 5; type = ''; }
    const t = enc.encode(type), short = pay.length < 256, n = pay.length;
    out.push((i ? 0 : 128) | (i === rs.length - 1 ? 64 : 0) | (short ? 16 : 0) | tnf, t.length, ...(short ? [n] : [n >>> 24, (n >>> 16) & 255, (n >>> 8) & 255, n & 255]), ...t, ...pay);
  });
  return Uint8Array.from(out);
}
