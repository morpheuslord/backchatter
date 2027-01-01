import {useEffect, useRef} from 'react';
import {qs, useData} from '@/lib/api';
import {add, css, fc, ln, pt, ring, src, type Map_} from '@/lib/map';

type Spots = {of: number; spots: {lat: number; lon: number; dbm: number}[]; rings: {at: string; lat: number; lon: number; metres: number; within: number}[]};
/** Where one transmitter was heard. `rec` is the id of its newest record, `key` what names it, and `fresh` the list it was picked from: a
 *  new list asks again, and the old answer stays until the next one is there. */
export function useSpots(kind: 'tower' | 'wifi' | 'ble', rec: string | null | undefined, key: string | null, device: string, fresh: any): Spots | null {
  const last = useRef<{key: string; data: Spots | null}>({key: '', data: null}), name = `${device} ${key}`, path = rec ? `/places/${kind}/${rec}${qs({device})}` : null, q = useData<Spots>(path);
  useEffect(() => { if (path) q.reload(); }, [fresh]); // eslint-disable-line
  if (path && q.path === path && q.data) last.current = {key: name, data: q.data};
  return path && last.current.key === name ? last.current.data : null;
}
/** The spots, bigger where it was stronger, and a ring for each measured distance. Call it before the layers that belong on top. */
export function drawSpots(m: Map_, s: Spots | null) {
  src(m, 'spots', fc((s?.spots ?? []).map(x => pt([x.lon, x.lat], {s: x.dbm}))));
  src(m, 'ta', fc((s?.rings ?? []).map(r => ln(ring([r.lon, r.lat], (r.metres + r.within / 2) / 1000)))));
  add(m, {id: 'spots', type: 'circle', source: 'spots', paint: {'circle-radius': ['interpolate', ['linear'], ['get', 's'], -115, 2.5, -45, 10], 'circle-color': css('--ok'), 'circle-opacity': .55, 'circle-stroke-color': css('--bg'), 'circle-stroke-width': 1}});
  add(m, {id: 'ta', type: 'line', source: 'ta', paint: {'line-color': css('--ink'), 'line-width': 1.2, 'line-opacity': .6}});
}
