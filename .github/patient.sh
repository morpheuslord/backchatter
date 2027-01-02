#!/usr/bin/env bash
# Runs a command, and runs it again after a pause if a download server was busy or out of reach,
# or if a part of the Android SDK or a git copy arrived broken. Any other failure counts at once.
#   .github/patient.sh COMMAND...
set -uo pipefail
log=$(mktemp); trap 'rm -f "$log"' EXIT
for wait in ${WAITS:-30 90 180 300 0}; do
  "$@" 2>&1 | tee "$log"
  result=${PIPESTATUS[0]}
  [ "$result" = 0 ] && exit 0
  grep -qE "status code:? (429|5[0-9][0-9])|Too Many Requests|Could not (GET|HEAD)|Connection reset|Read timed out|[Cc]onnect timed out|Remote host terminated|UnknownHostException|Temporary failure in name resolution|returned error: (429|5[0-9][0-9])|Could not resolve host|RPC failed|early EOF|Archive is not a ZIP archive|Error reading Zip content|Failed to install the following SDK components" "$log" || exit "$result"
  [ "$wait" = 0 ] && break
  rm -rf "${ANDROID_HOME:-/nonexistent}/.temp"  # what is left of a broken download
  echo "::warning::A download failed. Trying again in $wait seconds."
  sleep "$wait"
done
exit "$result"
