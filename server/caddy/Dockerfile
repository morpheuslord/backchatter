# Caddy with the Cloudflare DNS module, so a server that isn't reachable from the internet still gets a public certificate.
FROM caddy:2.11-builder AS build
RUN xcaddy build v2.11.9 --with github.com/caddy-dns/cloudflare@v0.2.4 \
  --replace github.com/klauspost/compress=github.com/klauspost/compress@v1.20.2 --replace golang.org/x/net=golang.org/x/net@v0.64.0

FROM caddy:2.11
RUN apk upgrade --no-cache
COPY --from=build /usr/bin/caddy /usr/bin/caddy
COPY Caddyfile Lab.caddyfile common.caddy /etc/caddy/
