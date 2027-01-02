#!/bin/sh
# Puts a backup back: scripts/restore.sh backups/backchatter-2027-01-01_0300.tar.age key.txt
# key.txt holds the AGE-SECRET-KEY line. Everything now on this server is replaced.
# A backup of an older version is fine: the server brings it up to date when it starts.
set -eu
cd "$(dirname "$0")/.."
[ $# = 2 ] && [ -f "$1" ] && [ -f "$2" ] || { sed -n '2,3p' "$0"; exit 2; }
backup=$(basename "$1")
printf 'This replaces the database, keys and files of this server with %s. Type yes: ' "$backup"
read -r answer
[ "$answer" = yes ] || exit 1
# Whatever happens from here on, the services start again.
trap 'code=$?; trap - EXIT; [ $code = 0 ] || echo "The restore did not finish. The reason is above."; docker compose up -d || code=1; exit $code' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
docker compose stop caddy web api ingest worker ai
docker compose up -d --wait postgres
docker compose run --rm --no-deps -T --user root --cap-add DAC_OVERRIDE --cap-add CHOWN --cap-add FOWNER \
  -v "$(realpath "$(dirname "$1")"):/from:ro,z" -v "$(realpath "$2"):/key:ro,z" \
  -v backchatter_keys:/to/keys -v backchatter_ai-keys:/to/ai-keys -v backchatter_files:/to/data \
  -e BACKUP="$backup" worker sh -euc '
    work=/to/data/.restore; rm -rf $work; mkdir -m 700 $work; trap "rm -rf $work" EXIT
    PGPASSWORD=$(cat /secrets/postgres/postgres); export PGPASSWORD
    sql() { psql -X -q -v ON_ERROR_STOP=1 -h postgres -U backchatter -d backchatter "$@"; }
    age -d -i /key -o $work/all.tar "/from/$BACKUP" || { echo "This key does not open the backup, or the backup is damaged. Nothing was changed."; exit 1; }
    tar -x -C $work -f $work/all.tar; rm $work/all.tar
    # All or nothing, in one step. The old tables go first, also those that the version of the backup did not have yet.
    { echo "SET client_min_messages=warning; BEGIN; DROP SCHEMA public CASCADE; CREATE SCHEMA public AUTHORIZATION pg_database_owner; GRANT USAGE ON SCHEMA public TO PUBLIC;"
      pg_restore --no-owner -f - $work/database.dump && echo "COMMIT;" || printf "\n\\\\.\nthe backup ends too early;\n"
    } | sql -o /dev/null || { echo "The database could not be restored. The one from before is still there."; exit 1; }
    for k in $work/keys/*; do case $k in */ai.key) cp "$k" /to/ai-keys/;; *) cp "$k" /to/keys/;; esac; done
    rm -rf /to/data/packets  # the database no longer knows them, and new ones would get the same names
    n=0; damaged=0
    right() { [ "$(sha256sum < "$1")" = "$2  -" ]; }
    for f in /from/files/*.age; do
      [ -e "$f" ] || break
      sha=$(basename "$f" .age); to=/to/data/files/$(echo "$sha" | cut -c1-2)/$sha
      if [ -e "$to" ] && right "$to" "$sha"; then continue; fi
      mkdir -p "$(dirname "$to")"
      if age -d -i /key "$f" > "$to.part" && right "$to.part" "$sha"; then mv "$to.part" "$to"; n=$((n+1))
      else rm -f "$to.part"; damaged=$((damaged+1)); echo "Damaged in the backup, left out: files/$sha.age"; fi
    done
    sql -At -c "SELECT sha FROM files WHERE complete ORDER BY sha" > $work/known
    gone=0
    while read -r sha; do
      [ -s "/to/data/files/$(echo "$sha" | cut -c1-2)/$sha" ] || { gone=$((gone+1)); echo "Not in the backup: file $sha"; }
    done < $work/known
    sync
    chown -R 10001:10001 /to/data /to/keys /to/ai-keys
    echo "Database and keys are back, and $n files."
    [ $((damaged+gone)) = 0 ] || echo "Listed above: files damaged in the backup: $damaged, files that records name and that are not here now: $gone. Everything else is back."'
