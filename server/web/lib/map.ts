// Maps in the app's own greys. The world is built in. Streets come from this server, which fetches them square by square.
import * as ML from 'maplibre-gl';
import type {Feature, FeatureCollection, Position} from 'geojson';

ML.setWorkerUrl('/maplibre/maplibre-gl-worker.mjs');

export type Map_ = ML.Map;
export const css = (v: string) => getComputedStyle(document.documentElement).getPropertyValue(v).trim();
const dark = () => document.documentElement.dataset.mode === 'dark';
export const fc = (features: Feature[]): FeatureCollection => ({type: 'FeatureCollection', features});
const f = (type: any, coordinates: any, properties = {}): Feature => ({type: 'Feature', properties, geometry: {type, coordinates}});
export const pt = (c: Position, p = {}) => f('Point', c, p), ln = (c: Position[], p = {}) => f('LineString', c, p);
export const font = ['Archivo'];

let has: Promise<string> | undefined;
/** Empty when streets can be drawn, otherwise why not. Asked again on the next map after a failure. */
export const streets = () => (has ??= fetch('/api/map/0/0/0').then(async r => (r.ok ? '' : (await r.json()).detail ?? 'no answer'), () => 'the server can’t be reached').then(w => { if (w) has = undefined; return w; }));

const tone = () => (dark() ? {land: '#0b0b0b', water: '#1d1d1d', green: '#121212', street: '#1e1e1e', mid: '#2c2c2c', big: '#3d3d3d', lab: '#8c8c8c'} : {land: '#fafafa', water: '#e4e4e4', green: '#f1f1f1', street: '#ececec', mid: '#dcdcdc', big: '#c9c9c9', lab: '#6a6a6a'});
const grid = () => {
  const g: Feature[] = [];
  for (let x = -180; x < 180; x += 30) g.push(ln(Array.from({length: 41}, (_, i) => [x, i * 4 - 80])));
  for (let y = -60; y <= 60; y += 30) g.push(ln(Array.from({length: 91}, (_, i) => [i * 4 - 180, y])));
  return fc(g);
};
export function worldStyle(globe: boolean): any {
  return {version: 8, projection: {type: globe ? 'globe' : 'mercator'}, sources: {land: {type: 'geojson', data: '/data/land.json', attribution: 'Land: Natural Earth'}, grid: {type: 'geojson', data: grid()}},
    layers: [{id: 'bg', type: 'background', paint: {'background-color': dark() ? '#121212' : '#f2f2f2'}}, {id: 'land', type: 'fill', source: 'land', paint: {'fill-color': dark() ? '#333' : '#d2d2d2'}}, {id: 'grid', type: 'line', source: 'grid', paint: {'line-color': dark() ? '#fff' : '#000', 'line-opacity': .09}}]};
}
/** The built-in world up to zoom 8, then streets if there are any. Layer names and classes are those of the OpenMapTiles schema. */
export function cityStyle(detail: boolean): any {
  const t = tone(), w = (a: number) => ['interpolate', ['exponential', 1.6], ['zoom'], 7, a * .25, 11, a * .5, 14, a * 1.6, 17, a * 6], top = detail ? 8 : 24;
  const road = (id: string, kinds: string[], c: string, a: number, minzoom = 8) => ({id, type: 'line', source: 'm', 'source-layer': 'transportation', minzoom, filter: ['in', ['get', 'class'], ['literal', kinds]], layout: {'line-cap': 'round', 'line-join': 'round'}, paint: {'line-color': c, 'line-width': w(a)}});
  const name = ['coalesce', ['get', 'name:en'], ['get', 'name:latin'], ['get', 'name']], halo = {'text-color': t.lab, 'text-halo-color': t.land, 'text-halo-width': 1.6};
  const city = (r: number) => ({id: `city${r}`, type: 'symbol', source: 'cities', minzoom: [0, 2.5, 4.5, 6][r], maxzoom: top, filter: ['==', ['get', 'r'], r], layout: {'text-field': ['get', 'n'], 'text-font': font, 'text-size': [14, 13, 12, 11.5][r], 'text-padding': 8, 'symbol-sort-key': r}, paint: halo});
  return {version: 8, sources: {land: {type: 'geojson', data: '/data/land.json', attribution: 'World: Natural Earth, GeoNames'}, borders: {type: 'geojson', data: '/data/borders.json'}, cities: {type: 'geojson', data: '/data/cities.json'},
    ...(detail && {m: {type: 'vector', tiles: [`${location.origin}/api/map/{z}/{x}/{y}`], minzoom: 8, maxzoom: 14, attribution: 'Streets: <a href="https://openfreemap.org">OpenFreeMap</a> <a href="https://www.openmaptiles.org/">© OpenMapTiles</a> Data from <a href="https://www.openstreetmap.org/copyright">OpenStreetMap</a>'}})}, layers: [
    {id: 'bg', type: 'background', paint: {'background-color': t.water}},
    {id: 'land', type: 'fill', source: 'land', maxzoom: top, paint: {'fill-color': t.land}}, {id: 'borders', type: 'line', source: 'borders', maxzoom: top, paint: {'line-color': t.big, 'line-width': 1}},
    ...(detail ? [{id: 'earth', type: 'background', minzoom: 8, paint: {'background-color': t.land}},
      {id: 'cover', type: 'fill', source: 'm', 'source-layer': 'landcover', filter: ['in', ['get', 'class'], ['literal', ['wood', 'grass', 'wetland']]], paint: {'fill-color': t.green}}, {id: 'park', type: 'fill', source: 'm', 'source-layer': 'park', paint: {'fill-color': t.green}},
      {id: 'water', type: 'fill', source: 'm', 'source-layer': 'water', paint: {'fill-color': t.water}}, {id: 'river', type: 'line', source: 'm', 'source-layer': 'waterway', minzoom: 10, paint: {'line-color': t.water, 'line-width': 1.2}},
      {id: 'house', type: 'fill', source: 'm', 'source-layer': 'building', minzoom: 15, paint: {'fill-color': t.street}},
      road('minor', ['minor', 'service', 'track', 'path', 'busway'], t.street, 1, 12), road('rail', ['rail', 'transit'], t.mid, .6, 10), road('major', ['trunk', 'primary', 'secondary', 'tertiary'], t.mid, 1.4), road('high', ['motorway'], t.big, 2),
      {id: 'rl', type: 'symbol', source: 'm', 'source-layer': 'transportation_name', minzoom: 13.2, layout: {'symbol-placement': 'line', 'text-field': name, 'text-font': font, 'text-size': 11.5, 'symbol-spacing': 400}, paint: halo},
      {id: 'place', type: 'symbol', source: 'm', 'source-layer': 'place', minzoom: 8, filter: ['!', ['in', ['get', 'class'], ['literal', ['continent', 'country', 'state', 'province']]]], layout: {'text-field': name, 'text-font': font, 'text-size': ['match', ['get', 'class'], 'city', 14, 'town', 13, 12], 'text-padding': 14, 'text-max-width': 8, 'symbol-sort-key': ['coalesce', ['get', 'rank'], 99]}, paint: halo}] : []),
    ...[0, 1, 2, 3].map(city)]};
}
/** A map whose own layers come back after a switch between light and dark. */
export function mount(el: HTMLElement, o: {style: () => any; draw: (m: ML.Map) => void; center?: [number, number]; zoom?: number}) {
  const m: ML.Map & {ready?: boolean} = new ML.Map({container: el, style: o.style(), attributionControl: false, fadeDuration: 0, center: o.center ?? [0, 20], zoom: o.zoom ?? 1.2, maxZoom: 20, dragRotate: false, pitchWithRotate: false});
  m.addControl(new ML.AttributionControl({compact: true}), 'bottom-right');
  m.addControl(new ML.NavigationControl({showCompass: false}), 'top-right');
  m.touchZoomRotate.disableRotation();
  m.on('style.load', () => { m.ready = true; o.draw(m); });
  const th = () => { m.ready = false; m.setStyle(o.style(), {diff: false}); };
  addEventListener('bc-theme', th);
  const ro = new ResizeObserver(() => m.resize());
  ro.observe(el);
  return {m, redraw: () => m.ready && o.draw(m), end: () => { removeEventListener('bc-theme', th); ro.disconnect(); m.remove(); }};
}
export const src = (m: ML.Map, id: string, data: FeatureCollection) => { const s = m.getSource(id) as ML.GeoJSONSource | undefined; if (s) s.setData(data); else m.addSource(id, {type: 'geojson', data}); };
export const add = (m: ML.Map, l: any) => { if (!m.getLayer(l.id)) m.addLayer(l); };
export function fit(m: ML.Map, pts: [number, number][], maxZoom = 15) {
  if (!pts.length) return;
  const b = new ML.LngLatBounds(pts[0], pts[0]);
  pts.forEach(p => b.extend(p));
  m.fitBounds(b, {padding: 60, maxZoom, duration: 0});
}
const R = 6371;
export const ring = ([lon, lat]: [number, number], km: number, n = 72): Position[] => {
  const c: Position[] = [], a = lat * Math.PI / 180, d = km / R;
  for (let i = 0; i <= n; i++) {
    const b = i / n * 2 * Math.PI, y = Math.asin(Math.sin(a) * Math.cos(d) + Math.cos(a) * Math.sin(d) * Math.cos(b));
    let x = lon + Math.atan2(Math.sin(b) * Math.sin(d) * Math.cos(a), Math.cos(d) - Math.sin(a) * Math.sin(y)) * 180 / Math.PI;
    if (c.length) { while (x - c[c.length - 1][0] > 180) x -= 360; while (x - c[c.length - 1][0] < -180) x += 360; }
    c.push([x, y * 180 / Math.PI]);
  }
  return c;
};
/** Splits a path where it crosses the date line. */
export const cut = (p: Position[]) => p.reduce<Position[][]>((a, q) => { const l = a[a.length - 1], z = l[l.length - 1]; if (z && Math.abs(q[0] - z[0]) > 180) a.push([q]); else l.push(q); return a; }, [[]]).filter(x => x.length > 1);
