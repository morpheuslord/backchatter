# Caddy with the Cloudflare DNS module, so a server that isn't reachable from the internet still gets a public certificate.
# go.mod pins each part it's made of: Caddy's own release holds older ones with known problems.
FROM golang:1.27-alpine AS build
ENV CGO_ENABLED=0
WORKDIR /src
COPY main.go go.mod go.sum ./
RUN go build -trimpath -ldflags="-s -w" -o /usr/bin/caddy .

FROM caddy:2.11
RUN apk upgrade --no-cache
COPY --from=build /usr/bin/caddy /usr/bin/caddy
COPY Caddyfile Lab.caddyfile common.caddy /etc/caddy/
