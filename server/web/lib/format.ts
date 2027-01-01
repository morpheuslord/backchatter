const two = (n: number) => n.toLocaleString('en-GB');
export const DAY = 864e5;
export const num = (n: any) => two(Number(n ?? 0));
const D = (v: any) => new Date(v);
export const date = (t: any, o: Intl.DateTimeFormatOptions = {day: 'numeric', month: 'short'}) => new Intl.DateTimeFormat('en-GB', o).format(D(t));
export const time = (t: any, s = false) => new Intl.DateTimeFormat('en-GB', {hour: '2-digit', minute: '2-digit', ...(s ? {second: '2-digit'} : {})}).format(D(t));
export const when = (t: any) => {
  const y = D(t).getFullYear() !== new Date().getFullYear();
  return `${date(t, {day: 'numeric', month: 'short', ...(y ? {year: 'numeric'} : {})})} ${time(t)}`;
};
/** The day and the time to the second */
export const stamp = (t: any) => `${when(t)}:${String(D(t).getSeconds()).padStart(2, '0')}`;
/** From one moment to another. The day is there twice only when it changes. */
export const period = (a: any, b: any) => `${stamp(a)} to ${date(a) === date(b) && D(b).getTime() - D(a).getTime() < DAY ? time(b, true) : stamp(b)}`;
export const size = (b: any) => {
  const n = Number(b ?? 0);
  return n >= 1e9 ? `${(n / 1e9).toFixed(1)} GB` : n >= 1e6 ? `${(n / 1e6).toFixed(1)} MB` : n >= 1e3 ? `${Math.round(n / 1e3)} KB` : `${n} B`;
};
export const ago = (t: any) => {
  if (!t) return 'never';
  const s = (Date.now() - +D(t)) / 1e3;
  return s < 60 ? 'just now' : s < 3600 ? `${Math.floor(s / 60)} min ago` : s < 86400 ? `${Math.floor(s / 3600)} h ago` : when(t);
};
export const span = (s: number) => {
  s = Math.round(s);
  return s < 60 ? `${s} s` : s < 3600 ? `${Math.round(s / 60)} min` : `${Math.floor(s / 3600)} h${s % 3600 >= 60 ? ` ${Math.floor((s % 3600) / 60)} min` : ''}`;
};
export const clock = (s: number) => {
  s = Math.max(0, Math.round(s));
  const h = Math.floor(s / 3600), m = Math.floor((s % 3600) / 60), x = String(s % 60).padStart(2, '0');
  return h ? `${h}:${String(m).padStart(2, '0')}:${x}` : `${m}:${x}`;
};
export const clamp = (v: number, a: number, b: number) => Math.min(b, Math.max(a, v));
export const keep = (d: number | null) => (d == null ? 'Always' : d % 365 === 0 ? `${d / 365} year${d === 365 ? '' : 's'}` : plural(d, 'day'));
export const plural = (n: number, one: string, many = one + 's') => `${num(n)} ${n === 1 ? one : many}`;
export const truthy = (v: any) => v != null && v !== '' && v !== false && v !== 'false';
export const dir = (a: number) => ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'][Math.round(a / 45) % 8];

/** App names by package, filled in once the page has them. */
export const apps: {names: Record<string, string>} = {names: {}};
export const appName = (pkg?: string | null) => apps.names[pkg ?? ''] ?? pkg ?? '';
/** How something reached the server */
export const way = (route: string) => ({lan: 'Your network', lab: 'Your network, encrypted'} as any)[route] ?? 'Tunnel';
