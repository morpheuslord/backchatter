// Passkeys, and the contents key that only a passkey can open.
// The key is encrypted here, in the browser, with a secret the passkey gives (WebAuthn PRF). The server stores only the encrypted form.
import {api, raw} from './api';

const bytes = (t: string) => Uint8Array.from(atob(t.replace(/-/g, '+').replace(/_/g, '/')), c => c.charCodeAt(0));
export const text = (b: ArrayBuffer | Uint8Array) =>
  btoa(String.fromCharCode(...(b instanceof Uint8Array ? b : new Uint8Array(b)))).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
const SALT = () => crypto.subtle.digest('SHA-256', new TextEncoder().encode('backchatter/1 contents key'));
const prfOf = (c: any): ArrayBuffer | undefined => c.getClientExtensionResults()?.prf?.results?.first;

export const supported = () => typeof window !== 'undefined' && !!window.PublicKeyCredential && window.isSecureContext;

function out(c: any) {
  const r = c.response, f = (k: string) => (r[k] ? text(r[k]) : undefined);
  return {id: c.id, rawId: text(c.rawId), type: c.type, clientExtensionResults: {}, authenticatorAttachment: c.authenticatorAttachment ?? undefined,
    response: {clientDataJSON: f('clientDataJSON'), attestationObject: f('attestationObject'), authenticatorData: f('authenticatorData'),
      signature: f('signature'), userHandle: f('userHandle'), transports: r.getTransports?.()}};
}
async function make(o: any) {
  const c = await navigator.credentials.create({publicKey: {...o, challenge: bytes(o.challenge), user: {...o.user, id: bytes(o.user.id)},
    excludeCredentials: (o.excludeCredentials ?? []).map((x: any) => ({...x, id: bytes(x.id)})), extensions: {prf: {eval: {first: await SALT()}}} as any}});
  if (!c) throw new Error('No passkey was made');
  return c;
}
async function use(o: any) {
  const c = await navigator.credentials.get({publicKey: {...o, challenge: bytes(o.challenge), allowCredentials: [],
    extensions: {prf: {eval: {first: await SALT()}}} as any}});
  if (!c) throw new Error('No passkey was used');
  return c;
}
export const why = (e: any) => (e?.name === 'NotAllowedError' ? 'The passkey was cancelled or took too long.' : e?.name === 'InvalidStateError'
  ? 'This device already has a passkey here.' : e?.message || 'That didn’t work.');

async function wrapKey(prf: ArrayBuffer) {
  const k = await crypto.subtle.importKey('raw', prf, 'HKDF', false, ['deriveKey']);
  return crypto.subtle.deriveKey({name: 'HKDF', hash: 'SHA-256', salt: new Uint8Array(32), info: new TextEncoder().encode('backchatter/1 wrap')}, k,
    {name: 'AES-GCM', length: 256}, false, ['encrypt', 'decrypt']);
}
async function saveWrap(passkey: string, prf: ArrayBuffer, key: string) {
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const c = new Uint8Array(await crypto.subtle.encrypt({name: 'AES-GCM', iv}, await wrapKey(prf), bytes(key)));
  await raw('/auth/wrap', {method: 'PUT', body: {passkey, wrap: `${text(iv)}.${text(c)}`}});
}
async function openWrap(prf: ArrayBuffer, wrap: string) {
  const [iv, c] = wrap.split('.').map(bytes);
  return text(await crypto.subtle.decrypt({name: 'AES-GCM', iv}, await wrapKey(prf), c));
}

export async function setup(code: string, name: string, days: number | null) {
  const o = await api('/auth/setup/begin', {method: 'POST', body: {code}});
  const c = await make(o.options);
  const r = await api('/auth/setup/finish', {method: 'POST', body: {ticket: o.ticket, credential: out(c), name, days}});
  const prf = prfOf(c);
  if (prf) await saveWrap(r.passkey, prf, r.contents_key).catch(() => {});
  return {...r, opens: !!prf};
}
export async function signIn(days: number | null) {
  const o = await api('/auth/login/begin', {method: 'POST'});
  return api('/auth/login/finish', {method: 'POST', body: {ticket: o.ticket, credential: out(await use(o.options)), days}});
}
/** On the plain LAN address, where passkeys can't work: the paired phone signs in, or proves it's still you. */
export const byPhone = (days: number | null = null) => raw('/auth/phone', {method: 'POST', body: {days}});
/** Proves it's still you. Where the passkey can, this also opens the contents key. */
export async function prove(): Promise<{passkey: string; prf?: ArrayBuffer; key?: string}> {
  const o = await raw('/auth/prove/begin', {method: 'POST'});
  const c: any = await use(o.options), prf = prfOf(c);
  await raw('/auth/prove/finish', {method: 'POST', body: {ticket: o.ticket, credential: out(c)}});
  const wrap = o.wraps[c.id];
  return {passkey: c.id, prf, key: prf && wrap ? await openWrap(prf, wrap).catch(() => undefined) : undefined};
}
export async function unlockWith(key: string, p?: {passkey: string; prf?: ArrayBuffer}) {
  await raw('/auth/unlock', {method: 'POST', body: {key: key.trim()}});
  if (p?.prf) await saveWrap(p.passkey, p.prf, key.trim()).catch(() => {});
}
export async function addPasskey(name: string) {
  const o = await api('/auth/passkeys/begin', {method: 'POST'});
  return api('/auth/passkeys/finish', {method: 'POST', body: {ticket: o.ticket, credential: out(await make(o.options)), name}});
}
