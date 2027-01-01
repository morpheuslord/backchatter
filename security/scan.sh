#!/usr/bin/env bash
# The security scans, the same on your computer and on GitHub. Put the tools on your PATH first: security/install.sh.
#   security/scan.sh                 everything
#   security/scan.sh code secrets    only these: rules, code, secrets, deps, workflows, guardrails
set -uo pipefail
cd "$(dirname "$0")/.."
export SEMGREP_ENABLE_VERSION_CHECK=0 SEMGREP_SEND_METRICS=off
RULES=58d30412abfcfc47500ad2c6ffd5915741b18916 # github.com/semgrep/semgrep-rules
cache=${XDG_CACHE_HOME:-$HOME/.cache}/backchatter-rules-$RULES

rules() { security/check-rules.sh; }

code() {
  # Our own rules for Dart and Kotlin, and Semgrep's published security rules for everything else.
  if [ ! -f "$cache/.complete" ]; then
    rm -rf "$cache" && git init -q "$cache" && git -C "$cache" fetch -q --depth 1 https://github.com/semgrep/semgrep-rules "$RULES" &&
      git -C "$cache" checkout -q FETCH_HEAD && touch "$cache/.complete" || return 1
  fi
  local from=(--config security/semgrep) d
  while read -r d; do from+=(--config "$d"); done < <(
    cd "$cache" && find "$PWD"/{python,javascript,typescript,java/android,java/lang,kotlin,c,dockerfile,yaml/docker-compose,yaml/github-actions} \
      -type d -name security -not -path '*/security/*/security')
  # Left out, because what they report here was read by hand and is fine:
  #   memset: suggests memset_s for buffers that hold no secrets
  #   defused-xml, exec-audit: our own files, and commands with fixed arguments
  #   unencrypted-socket: the interceptor's sockets, which are wrapped in TLS right after
  #   non-literal-regexp: built from three fixed words
  #   exported_activity: guardrails.py checks every open part, with one explained exception
  #   use-of-md5: our own kotlin-weak-crypto finds it too, and knows the one place where Android asks for it
  #   tainted-url-host: takes any text with the Host header for a request to it. CodeQL's SSRF query follows real requests
  #   missing-user: Trivy checks the same, with the two exceptions explained in trivyignore.yaml
  local skip=(c/lang/security/insecure-use-memset python/lang/security/use-defused-xml python/lang/security/use-defused-xml-parse
    python/lang/security/audit/dangerous-asyncio-create-exec-audit kotlin/lang/security/unencrypted-socket
    java/lang/security/audit/crypto/unencrypted-socket javascript/lang/security/audit/detect-non-literal-regexp
    java/android/security/exported_activity kotlin/lang/security/use-of-md5
    python/django/security/injection/tainted-url-host dockerfile/security/missing-user)
  # Deleted from the copy, because Semgrep's own option needs a rule name that changes with the folder.
  (cd "$cache" && rm -f "${skip[@]/%/.yaml}")
  semgrep scan --error --quiet --severity ERROR --severity WARNING "${from[@]}" \
    --exclude tests --exclude server/e2e --exclude android/probe --sarif-output semgrep.sarif . </dev/null
  local result=$?
  # GitHub opens an alert even for a finding that the code marks as intended (nosemgrep), so those stay out of the upload.
  [ -f semgrep.sarif ] && python3 -Ic '
import json
s = json.load(open("semgrep.sarif"))
for r in s["runs"]: r["results"] = [x for x in r["results"] if not x.get("suppressions")]
json.dump(s, open("semgrep.sarif", "w"))'
  # Proof that Dart was read, and not skipped.
  local dart; dart=$(semgrep scan --quiet --json --config security/semgrep/dart.yaml lib </dev/null | python3 -Ic '
import json, sys
d = json.load(sys.stdin)
for e in d["errors"]: print("could not read", e.get("path"), file=sys.stderr)
print(0 if d["errors"] else len(d["paths"]["scanned"]))')
  echo "Dart files read: $dart of $(git ls-files 'lib/*.dart' | wc -l)"
  [ "$dart" -ge "$(git ls-files 'lib/*.dart' | wc -l)" ] && return $result
}

secrets() { gitleaks git . -c .gitleaks.toml --no-banner --redact; }

deps() {
  # Dart, Python and npm packages from their lock files. Java and Kotlin ones are in app.yml, which has Gradle.
  trivy fs --quiet --scanners vuln --ignore-unfixed --exit-code 1 --skip-dirs firmware/deps . &&
    trivy config --quiet --severity HIGH,CRITICAL --ignorefile security/trivyignore.yaml --exit-code 1 --skip-dirs firmware/deps .
}

# ShellCheck checks the scripts inside them, where it is installed. Style tips are left out.
workflows() { SHELLCHECK_OPTS="-S warning" actionlint && zizmor --no-progress --quiet --offline --min-severity medium .github; }

guardrails() { python3 -I security/guardrails.py; }

[ $# -gt 0 ] || set -- rules code secrets deps workflows guardrails
failed=()
for part in "$@"; do
  case $part in rules | code | secrets | deps | workflows | guardrails) ;; *) echo "No such scan: $part" >&2; exit 2 ;; esac
  echo "== $part"
  "$part" || failed+=("$part")
done
[ ${#failed[@]} -eq 0 ] && echo "All clean: $*" || { echo "Look at: ${failed[*]}" >&2; exit 1; }
