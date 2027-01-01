// Places on a map for things heard by radio.
const M = 111320;
/** What the server says about where something stands. `placed` is false while only the spot it was heard from is known, `moves` is how
 *  far apart the spots are that can't both be right, `off` the circle it should lie in. All in metres. */
export type Place = {lat?: number; lon?: number; off?: number; places: number; phones: number; placed: boolean; rounded: boolean; moves?: number; why?: 'line' | 'agree'};
type In = {id: string; place?: Place | null; near: number};
/** Something placed stands where the server guesses. Of anything else only its distance is known, so it goes that far from the spot, each
 *  in another direction. `near` is that distance in metres. */
export function lay<T extends In>(N: T[]) {
  const groups: {at: [number, number]; r: number; of: T[]}[] = [], out: (T & {p: [number, number]; r: number; placed: boolean; from?: [number, number]})[] = [];
  for (const x of N) {
    const w = x.place;
    if (w?.lat == null || w.lon == null) continue;
    const at: [number, number] = [w.lon, w.lat], r = w.rounded ? w.off! : 0;
    if (w.placed) { out.push({...x, p: at, r: w.off!, placed: true}); continue; }
    const k = Math.cos(w.lat * Math.PI / 180), g = groups.find(g => g.r === r && Math.hypot((g.at[0] - at[0]) * k, g.at[1] - at[1]) * M < 25);
    if (g) g.of.push(x); else groups.push({at, r, of: [x]});
  }
  for (const g of groups) g.of.sort((a, b) => a.near - b.near || (a.id < b.id ? -1 : 1)).forEach((x, i) => {
    const a = i * 2.39996, d = Math.max(x.near, 2 + i * .6) / M;
    out.push({...x, from: g.at, r: g.r || x.near, placed: false, p: [g.at[0] + Math.sin(a) * d / Math.cos(g.at[1] * Math.PI / 180), g.at[1] + Math.cos(a) * d]});
  });
  return {out, groups};
}
/** A rough distance, never a false exact one. */
export const far = (m: number) => (m < 300 ? `${Math.max(1, m < 20 ? Math.round(m) : Math.round(m / 5) * 5)} m` : m < 950 ? `${Math.round(m / 50) * 50} m` : `${(m / 1000).toFixed(m < 9500 ? 1 : 0)} km`);
/** One line on what a position rests on. `near` is the distance guessed from the signal. */
export function basis(w?: Place | null, near?: number) {
  if (!w) return null;
  const from = `Heard from ${w.places} ${w.places === 1 ? 'spot' : 'spots'} by ${w.phones} ${w.phones === 1 ? 'phone' : 'phones'}`;
  if (w.moves) return `${from}, ${far(w.moves)} apart. It moves, so it is shown where it was last heard`;
  if (w.lat == null) return `${from}. A position needs 4 spots, at least 300 m apart`;
  if (w.rounded) return `${from}, within about ${far(w.off!)}, because the phone rounded the places`;
  if (w.why === 'line') return `${from}, all along one line, so it could be on either side of it. Walk around a corner to find out. About ${far(near ?? w.off!)} from the strongest spot`;
  if (w.why === 'agree') return `${from}, but the signals don’t fit one place. About ${far(near ?? w.off!)} from the strongest spot`;
  return w.placed ? `${from}, within about ${far(w.off!)}` : `${from}, about ${far(near ?? w.off!)} away, direction not known`;
}
