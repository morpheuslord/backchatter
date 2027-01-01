#!/usr/bin/env bash
# Plants one problem of each kind, in a temporary folder, and fails unless the scanners find it. A scanner that
# quietly skips Dart would otherwise look the same as clean code.
set -euo pipefail
cd "$(dirname "$0")/.."
export SEMGREP_ENABLE_VERSION_CHECK=0 SEMGREP_SEND_METRICS=off
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
fail() { echo "FAILED: $1" >&2; exit 1; }

mkdir "$t/rules" "$t/secret" "$t/deps"
cp security/semgrep/*.yaml "$t/rules"
cp security/semgrep/dart.fixture "$t/rules/dart.dart"
cp security/semgrep/kotlin.fixture "$t/rules/kotlin.kt"
semgrep --test "$t/rules" </dev/null 2>"$t/log" >"$t/out" || { cat "$t/out" "$t/log"; fail "a code rule missed its example"; }
for rule in $(sed -n 's/^  - id: //p' security/semgrep/*.yaml); do
  grep -qr "ruleid: $rule\$" security/semgrep/*.fixture || fail "$rule has no example"
done
echo "Code rules: every rule caught its planted Dart or Kotlin example"

# Made here, so that no key-shaped text sits in the repository.
key="AKIA$(LC_ALL=C tr -dc 'A-Z2-7' </dev/urandom | head -c 16 || true)"
echo "const k = '$key';" >"$t/secret/a.dart"
gitleaks dir "$t/secret" -c .gitleaks.toml --no-banner --redact >/dev/null 2>&1 && fail "gitleaks missed a key in a Dart file"
echo "Secrets: caught a key planted in a Dart file"

cat >"$t/deps/pubspec.lock" <<'L'
packages:
  http:
    dependency: "direct main"
    description:
      name: http
      url: "https://pub.dev"
    source: hosted
    version: "0.13.0"
sdks:
  dart: ">=3.0.0 <4.0.0"
L
trivy fs -q --scanners vuln --exit-code 0 --format json "$t/deps" >"$t/deps.json"
grep -q CVE-2020-35669 "$t/deps.json" || fail "trivy missed a vulnerable Dart package"
echo "Dependencies: caught a vulnerable package planted in a pubspec.lock"

mkdir "$t/app"
cp security/bad-manifest.fixture "$t/app/AndroidManifest.xml"
python3 -I security/guardrails.py --manifest "$t/app/AndroidManifest.xml" >"$t/guard" && fail "the guardrails passed a manifest that breaks them"
for word in BIND_ACCESSIBILITY_SERVICE SYSTEM_ALERT_WINDOW ".OpenActivity" allowBackup debuggable usesCleartextTraffic; do
  grep -qF "$word" "$t/guard" || fail "the guardrails missed $word"
done
echo "Guardrails: refused a manifest that breaks them"
