#!/bin/sh
# After run.sh: back up, lose everything, restore, and compare. Also checks the closed doors. Never run it on a server you use.
set -eu
cd "$(dirname "$0")/.."
count() { docker compose exec -T postgres psql -U backchatter -Atc "SELECT (SELECT count(*) FROM records), (SELECT count(*) FROM findings), (SELECT count(*) FROM files), (SELECT count(*) FROM passkeys), (SELECT md5(string_agg(id::text||body::text, '' ORDER BY id)) FROM records)"; }
disk() { docker compose exec -T api sh -c 'cd / && find keys data/files -type f ! -name "*.part" -exec sha256sum {} + | sort -k2'; docker compose exec -T ai sh -c 'cd / && find ai-keys -type f -exec sha256sum {} + | sort -k2'; }
echo "--- the tunnel without Cloudflare Access"
docker compose exec -T caddy wget -S -qO- http://127.0.0.1:8080/api/auth/state 2>&1 | grep HTTP/
docker compose exec -T caddy wget -S -qO- --header 'X-BC-Route: lab' http://127.0.0.1:8080/api/auth/state 2>&1 | grep HTTP/
docker compose cp caddy:/data/caddy/pki/authorities/local/root.crt /tmp/e2e/ca.crt 2>/dev/null
echo "--- the map without signing in"
curl -s --noproxy '*' --cacert /tmp/e2e/ca.crt -o /dev/null -w '%{http_code}\n' "https://$(sed -n 's/^DOMAIN=//p' .env)/maps/map.pmtiles"
echo "--- backup"
rm -rf backups && mkdir backups
scripts/backup-key.sh | sed -n 's/^AGE-SECRET-KEY.*/&/p' > /tmp/e2e/age.txt
[ -s /tmp/e2e/age.txt ] && echo "key made"
docker compose up -d --wait worker 2>&1 | tail -1
docker compose exec -T redis sh -c 'REDISCLI_AUTH="$REDIS_PASSWORD" redis-cli set run:backup 1' >/dev/null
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
