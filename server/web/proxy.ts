import {NextResponse, type NextRequest} from 'next/server';

// A fresh nonce for every page, so a script that isn't ours never runs, even if a captured page tries to add one.
export function proxy(request: NextRequest) {
  const nonce = Buffer.from(crypto.randomUUID()).toString('base64');
  const dev = process.env.NODE_ENV === 'development' ? " 'unsafe-eval'" : '';
  const csp = [
    "default-src 'self'", `script-src 'self' 'nonce-${nonce}' 'strict-dynamic'${dev}`, "style-src 'self' 'unsafe-inline'", "img-src 'self' data: blob:",
    "worker-src 'self' blob:", "connect-src 'self'", "font-src 'self'", "object-src 'none'", "base-uri 'none'", "form-action 'self'", "frame-ancestors 'none'",
  ].join('; ');
  const headers = new Headers(request.headers);
  headers.set('x-nonce', nonce);
  headers.set('content-security-policy', csp);
  const r = NextResponse.next({request: {headers}});
  r.headers.set('content-security-policy', csp);
  r.headers.set('cache-control', 'no-store');
  return r;
}
export const config = {matcher: ['/((?!_next/|api/|fonts/|data/|maps/|maplibre/|icon).*)']};
