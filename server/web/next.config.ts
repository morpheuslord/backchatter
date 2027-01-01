import type {NextConfig} from 'next';
import pkg from './package.json';

// In development the API runs beside this. In the containers Caddy sends /api there itself.
const api = process.env.API_URL;
export default {
  env: {NEXT_PUBLIC_VERSION: process.env.VERSION || pkg.version},
  output: 'standalone', poweredByHeader: false, reactStrictMode: false,
  rewrites: async () => (api ? [{source: '/api/:path*', destination: `${api}/api/:path*`}] : []),
} satisfies NextConfig;
