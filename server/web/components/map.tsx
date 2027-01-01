'use client';
import {useEffect, useRef, useState, type ReactNode} from 'react';
import {cityStyle, fit, mount, streets, worldStyle, type Map_} from '@/lib/map';

type P = {draw: (m: Map_) => void; layers: string[]; pick: (id: any) => void; at?: [number, number][]; go?: [number, number] | null; world?: boolean; globe?: boolean; children?: ReactNode; goZoom?: number; close?: number};
/** `draw` runs again whenever the page renders. `layers` can be clicked, and `pick` gets the feature's `id` property. */
export function MapView(p: P) {
  const box = useRef<HTMLDivElement>(null), h = useRef<ReturnType<typeof mount> | null>(null), now = useRef(p), fitted = useRef(false), [note, setNote] = useState('');
  now.current = p;
  useEffect(() => {
    let dead = false;
    (async () => {
      const why = p.world ? '' : await streets();
      if (dead) return;
      if (why) setNote(`No streets right now: ${why}. The built-in world map stays.`);
      try { h.current = mount(box.current!, {style: () => (p.world ? worldStyle(!!now.current.globe) : cityStyle(!why)), draw: m => now.current.draw(m), center: now.current.at?.[0], zoom: p.world ? 1.4 : 2}); }
      catch { return setNote('This browser can’t draw maps (WebGL is off).'); }
      const m = h.current.m, hit = (e: any, r: number) => { const ls = now.current.layers.filter(l => m.getLayer(l)); return ls.length ? m.queryRenderedFeatures([[e.point.x - r, e.point.y - r], [e.point.x + r, e.point.y + r]], {layers: ls})[0] : undefined; };
      m.on('click', e => now.current.pick(hit(e, 8)?.properties.id ?? null));
      m.on('mousemove', e => { m.getCanvas().style.cursor = hit(e, 3) ? 'pointer' : ''; });
      if (!p.world && now.current.at?.length) { fit(m, now.current.at, p.close); fitted.current = true; }
    })();
    return () => { dead = true; h.current?.end(); h.current = null; };
  }, []); // eslint-disable-line
  useEffect(() => { h.current?.redraw(); if (!p.world && h.current && !fitted.current && p.at?.length) { fit(h.current.m, p.at, p.close); fitted.current = true; } });
  useEffect(() => { const m: (Map_ & {ready?: boolean}) | undefined = h.current?.m, go = () => m?.setProjection({type: now.current.globe ? 'globe' : 'mercator'}); if (m?.ready) go(); else m?.once('style.load', go); }, [p.globe]);
  useEffect(() => { if (p.go && h.current) h.current.m.easeTo({center: p.go, zoom: p.world ? undefined : Math.max(h.current.m.getZoom(), p.goZoom ?? 14), duration: matchMedia('(prefers-reduced-motion:reduce)').matches ? 0 : 700}); }, [p.go?.[0], p.go?.[1]]); // eslint-disable-line
  return <div className="map"><div className="gl" ref={box} />{p.children}{note && <div className="key" style={{position: 'absolute', right: 12, bottom: 40, maxWidth: 300, zIndex: 3}}>{note}</div>}</div>;
}
export const Dot = ({c = 'var(--ink)', open}: {c?: string; open?: boolean}) => <svg width="12" height="12" aria-hidden="true"><circle cx="6" cy="6" r={open ? 4.5 : 5} fill={open ? 'none' : c} stroke={open ? c : 'none'} strokeWidth="1.6" /></svg>;
