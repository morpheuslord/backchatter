#!/bin/sh
# A fresh server from the built images, then the browser run. It deletes this compose project's volumes, so never run it on a server you use.
set -eu
cd "$(dirname "$0")/.."
export PYTHON="$PWD/backend/.venv/bin/python" ORIGIN="https://$(sed -n 's/^DOMAIN=//p' .env)" SHOTS="${SHOTS:-/tmp/e2e/shots}" BC_CA=/tmp/e2e/ca.crt
mkdir -p /tmp/e2e
"$PYTHON" e2e/ollama_stand_in.py >/tmp/e2e/model.log 2>&1 &
model=$!
trap 'kill $model' EXIT
docker compose down -v --remove-orphans >/dev/null 2>&1
docker compose up -d 2>&1 | tail -1
docker compose cp caddy:/data/caddy/pki/authorities/local/root.crt $BC_CA 2>/dev/null
SETUP_CODE=$(docker compose logs api | sed -n 's/.*Setup code: //p' | tail -1)
docker compose exec -T worker python - < e2e/orbits.py
host=${ORIGIN#https://}
SPKI=$(openssl s_client -connect "$host:443" -servername "$host" </dev/null 2>/dev/null | openssl x509 -pubkey -noout | openssl pkey -pubin -outform der | openssl dgst -sha256 -binary | base64)
export SETUP_CODE SPKI
env -u HTTPS_PROXY -u HTTP_PROXY -u https_proxy -u http_proxy node e2e/run.cjs
