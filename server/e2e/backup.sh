#!/bin/sh
# After run.sh: back up, lose everything, restore, and compare. Also checks the closed doors. Never run it on a server you use.
set -eu
cd "$(dirname "$0")/.."
count() { docker compose exec -T postgres psql -U backchatter -Atc "SELECT (SELECT count(*) FROM records), (SELECT count(*) FROM findings), (SELECT count(*) FROM files), (SELECT count(*) FROM passkeys), (SELECT md5(string_agg(id::text||body::text, '' ORDER BY id)) FROM records)"; }
disk() { docker compose exec -T api sh -c 'cd / && find keys data/files -type f ! -name "*.part" -exec sha256sum {} + | sort -k2'; docker compose exec -T ai sh -c 'cd / && find ai-keys -type f -exec sha256sum {} + | sort -k2'; }
door=http://$(docker inspect "$(docker compose ps -q caddy)" --format '{{(index .NetworkSettings.Networks "backchatter_edge").IPAddress}}'):8080
ask() { head -c "${2:-0}" /dev/zero > /tmp/e2e/body; [ -n "${2:-}" ] && set -- "$1" --data-binary @/tmp/e2e/body -H 'Content-Type: application/json'; p=$1; shift; curl -s --noproxy '*' -o /dev/null -w '%{http_code}' -H 'Host: backchatter.test' -H 'X-BC-Route: lab' "$@" "$door$p"; }
want() { got=$(ask "$2" ${3:-}); [ "$got" = "$1" ] && echo "ok $1 $2" || { echo "WRONG: $2 gave $got, not $1"; exit 1; }; }
echo "--- a stranger, who also claims to be on the lab network"
want 200 /api/auth/state
docker compose exec -T caddy wget -qO- --header 'Host: backchatter.test' --header 'X-BC-Route: lab' http://127.0.0.1:8080/api/auth/state; echo
for x in /api/records /api/overview /api/auth/access /api/ai/providers /api/map/0/0/0; do want 401 $x; done
want 413 /api/auth/login/finish 2000000
want 401 /ingest/v1/batches 8000000
want 413 /ingest/v1/pair 9500000
[ "$(docker compose ps --format '{{.Ports}}' | grep -o '[0-9.]*:[0-9]*->' | sort -u)" = "0.0.0.0:3333->
0.0.0.0:3443->" ] && echo "ok only ports 3333 and 3443 are open on this machine"
echo "--- backup"
mkdir -p backups; rm -rf backups/*; docker compose restart postgres 2>&1 | tail -1  # which gives the folder to the backup
scripts/backup-key.sh | sed -n 's/^AGE-SECRET-KEY.*/&/p' > /tmp/e2e/age.txt
[ -s /tmp/e2e/age.txt ] && echo "key made"
docker compose up -d --wait worker 2>&1 | tail -1
docker compose exec -T redis sh -c 'REDISCLI_AUTH="$(cat /secrets/redis/redis)" redis-cli set run:backup 1' >/dev/null
for _ in $(seq 40); do sleep 1; ls backups/*.age >/dev/null 2>&1 && [ "$(docker compose exec -T postgres psql -U backchatter -Atc "SELECT ok FROM jobs WHERE name='backup'")" = t ] && break; done
ls -l backups; docker compose exec -T postgres psql -U backchatter -Atc "SELECT ok, note FROM jobs WHERE name='backup'"
before=$(count); echo "$before"; disk > /tmp/e2e/disk-before; wc -l < /tmp/e2e/disk-before
echo "--- lose everything, then restore"
docker compose down -v 2>&1 | tail -1
docker compose up -d --wait api 2>&1 | tail -1
echo yes | scripts/restore.sh backups/backchatter-*.tar.age /tmp/e2e/age.txt > /tmp/e2e/restore.log 2>&1 || { cat /tmp/e2e/restore.log; exit 1; }
grep -v Container /tmp/e2e/restore.log
docker compose up -d --wait api ingest worker ai web 2>&1 | tail -1
after=$(count); echo "$after"; disk > /tmp/e2e/disk-after; diff /tmp/e2e/disk-before /tmp/e2e/disk-after && echo "KEYS AND FILES SAME"
[ "$before" = "$after" ] && echo "SAME" || { echo "DIFFERENT"; exit 1; }
docker compose logs 2>&1 | grep -iE "traceback|permission denied|decrypt" | head || true
