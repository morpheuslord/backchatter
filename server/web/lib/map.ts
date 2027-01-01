// Maps. The street map is a PMTiles file on this server, drawn in the app's own greys. Nothing is asked from the internet.
import * as ML from 'maplibre-gl';
import {Protocol} from 'pmtiles';
import type {Feature, FeatureCollection, Position} from 'geojson';

ML.setWorkerUrl('/maplibre/maplibre-gl-worker.mjs');
ML.addProtocol('pmtiles', new Protocol().tile);

export type Map_ = ML.Map;
export const css = (v: string) => getComputedStyle(document.documentElement).getPropertyValue(v).trim();
const dark = () => document.documentElement.dataset.mode === 'dark';
export const fc = (features: Feature[]): FeatureCollection => ({type: 'FeatureCollection', features});
const f = (type: any, coordinates: any, properties = {}): Feature => ({type: 'Feature', properties, geometry: {type, coordinates}});
export const pt = (c: Position, p = {}) => f('Point', c, p), ln = (c: Position[], p = {}) => f('LineString', c, p);
export const font = ['Archivo'];

let has: Promise<boolean> | undefined;
/** Whether scripts/get-map.sh has put a street map on this server. */
export const streets = () => (has ??= fetch('/maps/map.pmtiles', {headers: {range: 'bytes=0-6'}}).then(async r => r.ok && (await r.text()).startsWith('PMTiles')).catch(() => false));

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
// Layer names and kinds are those of the Protomaps basemap, version 4.
export function cityStyle(): any {
  const t = tone(), w = (a: number) => ['interpolate', ['exponential', 1.6], ['zoom'], 7, a * .25, 11, a * .5, 14, a * 1.6, 17, a * 6];
  const road = (id: string, kinds: string[], c: string, a: number, minzoom = 5) => ({id, type: 'line', source: 'm', 'source-layer': 'roads', minzoom, filter: ['in', ['get', 'kind'], ['literal', kinds]], layout: {'line-cap': 'round', 'line-join': 'round'}, paint: {'line-color': c, 'line-width': w(a)}});
  const name = ['coalesce', ['get', 'name:en'], ['get', 'name']], halo = {'text-color': t.lab, 'text-halo-color': t.land, 'text-halo-width': 1.6};
  return {version: 8, sources: {m: {type: 'vector', url: `pmtiles://${location.origin}/maps/map.pmtiles`, attribution: 'Map: <a href="https://www.openstreetmap.org/copyright">OpenStreetMap</a>, Protomaps'}}, layers: [
    {id: 'bg', type: 'background', paint: {'background-color': t.water}}, {id: 'earth', type: 'fill', source: 'm', 'source-layer': 'earth', paint: {'fill-color': t.land}},
    {id: 'green', type: 'fill', source: 'm', 'source-layer': 'landuse', filter: ['in', ['get', 'kind'], ['literal', ['park', 'forest', 'wood', 'grass', 'cemetery', 'golf_course', 'nature_reserve', 'national_park', 'garden']]], paint: {'fill-color': t.green}},
    {id: 'water', type: 'fill', source: 'm', 'source-layer': 'water', filter: ['==', ['geometry-type'], 'Polygon'], paint: {'fill-color': t.water}},
    road('minor', ['minor_road', 'other', 'path'], t.street, 1, 12), road('rail', ['rail'], t.mid, .6, 10), road('major', ['major_road'], t.mid, 1.4), road('high', ['highway'], t.big, 2),
    {id: 'rl', type: 'symbol', source: 'm', 'source-layer': 'roads', minzoom: 13.2, layout: {'symbol-placement': 'line', 'text-field': name, 'text-font': font, 'text-size': 11.5, 'symbol-spacing': 400}, paint: halo},
    {id: 'place', type: 'symbol', source: 'm', 'source-layer': 'places', layout: {'text-field': name, 'text-font': font, 'text-size': ['match', ['get', 'kind'], ['country', 'region'], 14, 'locality', 13.5, 12], 'text-padding': 14, 'text-max-width': 8}, paint: halo}]};
}
/** A map whose own layers come back after a switch between light and dark. */
export function mount(el: HTMLElement, o: {style: () => any; draw: (m: ML.Map) => void; center?: [number, number]; zoom?: number}) {
  const m: ML.Map & {ready?: boolean} = new ML.Map({container: el, style: o.style(), attributionControl: false, fadeDuration: 0, center: o.center ?? [0, 20], zoom: o.zoom ?? 1.2, maxZoom: 18, dragRotate: false, pitchWithRotate: false});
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
