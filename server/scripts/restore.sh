#!/bin/sh
# Puts a backup back: scripts/restore.sh backups/backchatter-2027-01-01_0300.tar.age key.txt
# key.txt holds the AGE-SECRET-KEY line. Everything now on this server is replaced.
set -eu
cd "$(dirname "$0")/.."
[ $# = 2 ] && [ -f "$1" ] && [ -f "$2" ] || { sed -n '2,3p' "$0"; exit 2; }
backup=$(basename "$1")
printf 'This replaces the database, keys and files of this server with %s. Type yes: ' "$backup"
read -r answer
[ "$answer" = yes ] || exit 1
docker compose stop caddy web api ingest worker ai
docker compose up -d --wait postgres
docker compose run --rm --no-deps -T --user root --cap-add DAC_OVERRIDE --cap-add CHOWN --cap-add FOWNER \
  -v "$(realpath "$(dirname "$1")"):/from:ro,z" -v "$(realpath "$2"):/key:ro,z" \
  -v backchatter_keys:/to/keys -v backchatter_ai-keys:/to/ai-keys -v backchatter_files:/to/data \
  -e BACKUP="$backup" worker sh -euc '
    work=/to/data/.restore; rm -rf $work; mkdir -m 700 $work; trap "rm -rf $work" EXIT
    age -d -i /key "/from/$BACKUP" | tar -x -C $work
    PGPASSWORD=$(cat /secrets/postgres/postgres) pg_restore --clean --if-exists --no-owner --exit-on-error --single-transaction -h postgres -U backchatter -d backchatter $work/database.dump
    for k in $work/keys/*; do case $k in */ai.key) cp "$k" /to/ai-keys/;; *) cp "$k" /to/keys/;; esac; done
    n=0
    for f in /from/files/*.age; do
      [ -e "$f" ] || break
      sha=$(basename "$f" .age); to=/to/data/files/$(echo "$sha" | cut -c1-2); mkdir -p "$to"
      [ -e "$to/$sha" ] || { age -d -i /key "$f" > "$to/$sha.part"; echo "$sha  $to/$sha.part" | sha256sum -c --quiet; mv "$to/$sha.part" "$to/$sha"; n=$((n+1)); }
    done
    chown -R 10001:10001 /to/data /to/keys /to/ai-keys
    echo "Database and keys are back, and $n files."'
docker compose up -d
