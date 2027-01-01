# Caddy with the Cloudflare DNS module, so a server that isn't reachable from the internet still gets a public certificate.
FROM caddy:2.11-builder AS build
RUN xcaddy build v2.11.9 --with github.com/caddy-dns/cloudflare@v0.2.4

FROM caddy:2.11
COPY --from=build /usr/bin/caddy /usr/bin/caddy
COPY Caddyfile /etc/caddy/Caddyfile
