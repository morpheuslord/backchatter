'use client';
import dynamic from 'next/dynamic';

const S = {
  overview: dynamic(() => import('./overview')), live: dynamic(() => import('./live')), findings: dynamic(() => import('./findings')), collections: dynamic(() => import('./collections')),
  analysis: dynamic(() => import('./analysis')), history: dynamic(() => import('./history')), traffic: dynamic(() => import('./traffic')), apps: dynamic(() => import('./apps')),
  timeline: dynamic(() => import('./timeline')), bluetooth: dynamic(() => import('./bluetooth')), wifi: dynamic(() => import('./wifi')), towers: dynamic(() => import('./towers')), satellites: dynamic(() => import('./satellites')),
  radio: dynamic(() => import('./radio')), nfc: dynamic(() => import('./nfc')), cleaning: dynamic(() => import('./cleaning')), devices: dynamic(() => import('./devices')), access: dynamic(() => import('./access')),
};
export type Name = keyof typeof S;
export function Screen({name}: {name: Name}) { const X = S[name]; return <X />; }
