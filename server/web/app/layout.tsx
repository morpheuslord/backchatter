import type {Metadata, Viewport} from 'next';
import {headers} from 'next/headers';
import 'maplibre-gl/dist/maplibre-gl.css';
import './globals.css';

export const metadata: Metadata = {title: 'Backchatter', robots: 'noindex, nofollow', referrer: 'no-referrer'};
export const viewport: Viewport = {width: 'device-width', initialScale: 1};
const MODE = `{let t;try{t=localStorage.getItem('bc-theme')}catch{}document.documentElement.dataset.mode=t||(matchMedia('(prefers-color-scheme:dark)').matches?'dark':'light')}`;

export default async function Layout({children}) {
  const nonce = (await headers()).get('x-nonce') ?? undefined;
  return <html lang="en" suppressHydrationWarning><body><script nonce={nonce} suppressHydrationWarning dangerouslySetInnerHTML={{__html: MODE}} />{children}</body></html>;
}
