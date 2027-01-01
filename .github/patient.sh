#!/usr/bin/env bash
# Runs a command, and runs it again after a pause if a download server was busy or out of reach. Any other failure counts at once.
#   .github/patient.sh COMMAND...
set -uo pipefail
log=$(mktemp); trap 'rm -f "$log"' EXIT
for wait in ${WAITS:-30 90 180 300 0}; do
  "$@" 2>&1 | tee "$log"
  result=${PIPESTATUS[0]}
  [ "$result" = 0 ] && exit 0
  grep -qE "status code:? (429|5[0-9][0-9])|Too Many Requests|Could not (GET|HEAD)|Connection reset|Read timed out|[Cc]onnect timed out|Remote host terminated|UnknownHostException|Temporary failure in name resolution|returned error: (429|5[0-9][0-9])" "$log" || exit "$result"
  [ "$wait" = 0 ] && break
  echo "::warning::A download server was busy. Trying again in $wait seconds."
  sleep "$wait"
done
exit "$result"
