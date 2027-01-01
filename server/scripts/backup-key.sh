#!/bin/sh
# Makes the key pair for backups. The private half is shown once and kept nowhere.
set -eu
cd "$(dirname "$0")/.."
key=$(docker compose run --rm --no-deps -T --entrypoint age-keygen egress 2>/dev/null)
public=$(echo "$key" | sed -n 's/^# public key: //p')
[ -n "$public" ] || { echo "Could not make a key" >&2; exit 1; }
(umask 077; sed "s/^BACKUP_RECIPIENT=.*/BACKUP_RECIPIENT=$public/" .env > .env.new && mv .env.new .env)
echo "Save this away from the server. Without it no backup can be opened:"
echo
echo "$key" | grep '^AGE-SECRET-KEY'
echo
echo "The public half is in .env. Turn backups on with: docker compose up -d"
