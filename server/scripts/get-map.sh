#!/bin/sh
# Downloads street maps for an area, once: scripts/get-map.sh 76.8,12.7,78.0,13.3
# The four numbers are west, south, east, north. A city takes some 50 to 300 MB, and only that part is downloaded.
set -eu
cd "$(dirname "$0")/.."
[ $# -ge 1 ] || { sed -n '2,3p' "$0"; exit 2; }
run() { docker run --rm --user "$(id -u):$(id -g)" -v "$PWD/maps:/maps:z" protomaps/go-pmtiles:v1.31.2 "$@"; }
mkdir -p maps
from=${2:-}
if [ -z "$from" ]; then
  # Protomaps publishes one build a day and keeps the newest ones.
  for back in 1 2 3 4 5 6; do
    day=$(date -u -d "-$back day" +%Y%m%d 2>/dev/null || date -u -v "-${back}d" +%Y%m%d)
    if curl -sfI -o /dev/null "https://build.protomaps.com/$day.pmtiles"; then from=https://build.protomaps.com/$day.pmtiles; break; fi
  done
fi
[ -n "$from" ] || { echo "build.protomaps.com did not answer. Try again later." >&2; exit 1; }
run extract "$from" /maps/new.pmtiles --bbox="$1"
mv maps/new.pmtiles maps/map.pmtiles && chmod 644 maps/map.pmtiles
echo "Done. Reload the page to see streets."
