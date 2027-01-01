// MapLibre runs its worker from its own file, so both parts are served as they are.
import {copyFileSync, mkdirSync} from 'node:fs';
mkdirSync('public/maplibre', {recursive: true});
for (const f of ['maplibre-gl-worker.mjs', 'maplibre-gl-shared.mjs']) copyFileSync(`node_modules/maplibre-gl/dist/${f}`, `public/maplibre/${f}`);
