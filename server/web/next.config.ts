import type {NextConfig} from 'next';

// In development the API runs beside this. In the containers Caddy sends /api there itself.
const api = process.env.API_URL;
export default {
  output: 'standalone', poweredByHeader: false, reactStrictMode: false,
  rewrites: async () => (api ? [{source: '/api/:path*', destination: `${api}/api/:path*`}] : []),
} satisfies NextConfig;
