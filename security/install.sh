#!/usr/bin/env bash
# Puts the scanners in the folder you name, each at a fixed version and checked against its published SHA-256.
# Linux x86-64. Needs curl, and uv for the two Python tools.
set -euo pipefail
to=$(mkdir -p "${1:?usage: security/install.sh FOLDER}" && cd "$1" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

get() { # repository, tag, file, sha256, program
  curl -sSfL --retry 4 -o "$tmp/$3" "https://github.com/$1/releases/download/$2/$3"
  echo "$4  $tmp/$3" | sha256sum -c --quiet
  tar -xzf "$tmp/$3" -C "$to" "$5"
}
get gitleaks/gitleaks v8.30.1 gitleaks_8.30.1_linux_x64.tar.gz 551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb gitleaks &
get aquasecurity/trivy v0.77.0 trivy_0.77.0_Linux-64bit.tar.gz c9504e6ff8184b91e8e7266c84ad8538f76347f1e5488e07cb083855883cd9a6 trivy &
get rhysd/actionlint v1.7.12 actionlint_1.7.12_linux_amd64.tar.gz 8aca8db96f1b94770f1b0d72b6dddcb1ebb8123cb3712530b08cc387b349a3d8 actionlint &
UV_TOOL_BIN_DIR=$to uv tool install -q --force semgrep==1.190.0 &
UV_TOOL_BIN_DIR=$to uv tool install -q --force zizmor==1.34.0 &
for job in $(jobs -p); do wait "$job"; done
ls "$to"
