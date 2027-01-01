// Places on a map for things heard by radio.
const M = 111320;
type In = {id: string; lat: number | null; lon: number | null; places: number; off: number; near: number; rounded: boolean};
/** Heard from three spots or more it stands where the server guesses, with the circle it should lie in. Heard from fewer, only its
 *  distance is known, so it goes that far from the spot, each in another direction. `near` is that distance, `off` the circle, in metres. */
export function lay<T extends In>(N: T[]) {
  const groups: {at: [number, number]; r: number; of: T[]}[] = [], out: (T & {p: [number, number]; r: number; placed: boolean; from?: [number, number]})[] = [];
  for (const x of N) {
    if (x.lat == null || x.lon == null) continue;
    if (x.places >= 3 && !x.rounded) { out.push({...x, p: [x.lon, x.lat], r: x.off, placed: true}); continue; }
    const k = Math.cos(x.lat * Math.PI / 180), g = groups.find(g => Math.hypot((g.at[0] - x.lon!) * k, g.at[1] - x.lat!) * M < 25);
    if (g) g.of.push(x); else groups.push({at: [x.lon, x.lat], r: x.rounded ? x.off : 0, of: [x]});
  }
  for (const g of groups) g.of.sort((a, b) => a.near - b.near || (a.id < b.id ? -1 : 1)).forEach((x, i) => {
    const a = i * 2.39996, d = Math.max(x.near, 2 + i * .6) / M;
    out.push({...x, from: g.at, r: x.rounded ? x.off : x.near, placed: false, p: [g.at[0] + Math.sin(a) * d / Math.cos(g.at[1] * Math.PI / 180), g.at[1] + Math.cos(a) * d]});
  });
  return {out, groups};
}
