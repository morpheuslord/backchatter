#!/bin/sh
# A fresh server from the built images, then the browser run. It deletes this compose project's volumes, so never run it on a server you use.
set -eu
cd "$(dirname "$0")/.."
export PYTHON="$PWD/backend/.venv/bin/python" ORIGIN="https://$(sed -n 's/^DOMAIN=//p' .env)" SHOTS="${SHOTS:-/tmp/e2e/shots}" BC_CA=/tmp/e2e/ca.crt
mkdir -p /tmp/e2e
"$PYTHON" e2e/ollama_stand_in.py >/tmp/e2e/model.log 2>&1 &
model=$!
domain=${ORIGIN#https://}
trap 'kill $model; docker rm -f bc-cloudflare >/dev/null 2>&1' EXIT
docker rm -f bc-cloudflare >/dev/null 2>&1 || true
docker compose down -v --remove-orphans >/dev/null 2>&1
docker compose up -d 2>&1 | tail -1
# The stand-in runs outside the server's network and knows only this machine's address, like a cloudflared elsewhere.
LAN="$(hostname -I | cut -d" " -f1):$(sed -n 's/^PORT=//p' .env | grep . || echo 3333)"; export LAN
docker run -d --name bc-cloudflare -p 127.0.0.1:443:443 -e DOMAIN="$domain" -e LAN="$LAN" -v "$PWD/e2e/cloudflare.caddy:/c:ro" \
  ghcr.io/morpheuslord/backchatter-caddy:${VERSION:-latest} caddy run --config /c --adapter caddyfile >/dev/null
for _ in $(seq 30); do docker cp bc-cloudflare:/data/caddy/pki/authorities/local/root.crt $BC_CA 2>/dev/null && break; sleep 1; done
docker compose exec -T postgres psql -qU backchatter -c "INSERT INTO settings VALUES ('files_through_tunnel', 'true') ON CONFLICT (key) DO UPDATE SET value='true'"
SETUP_CODE=$(docker compose logs api | sed -n 's/.*Setup code: //p' | tail -1)
docker compose exec -T worker python - < e2e/orbits.py
# Made-up streets, for runs where OpenFreeMap can't be reached
[ ! -d /tmp/e2e/map ] || tar -C /tmp/e2e/map -c . | docker compose exec -T api sh -c 'mkdir -p /data/map && tar -x -C /data/map'
host=${ORIGIN#https://}
SPKI=$(openssl s_client -connect "$host:443" -servername "$host" </dev/null 2>/dev/null | openssl x509 -pubkey -noout | openssl pkey -pubin -outform der | openssl dgst -sha256 -binary | base64)
export SETUP_CODE SPKI
env -u HTTPS_PROXY -u HTTP_PROXY -u https_proxy -u http_proxy node e2e/run.cjs
