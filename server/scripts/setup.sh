#!/bin/sh
# Makes .env with fresh secrets. Safe to run again: it never replaces a value.
set -eu
cd "$(dirname "$0")/.."
umask 077
[ -f .env ] || cp .env.example .env
for name in POSTGRES_PASSWORD REDIS_PASSWORD PROXY_SECRET; do
  if grep -q "^$name=$" .env; then
    value=$(od -An -N32 -tx1 /dev/urandom | tr -d ' \n')
    sed "s/^$name=$/$name=$value/" .env > .env.new && mv .env.new .env
  fi
done
mkdir -p maps backups && chmod 755 maps
echo "Secrets are in .env. Now set DOMAIN and CERTIFICATE there, then run: docker compose up -d"
