#!/usr/bin/env bash
# Builds the files for a GitHub release into firmware/dist/release:
#   tools/release.sh v1.0.1
set -euo pipefail
cd "$(dirname "$0")/.."
version=${1#v}
# 19 characters is what the radio image's header holds.
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+([-+.][0-9A-Za-z.]+)?$ && ${#version} -le 19 ]] || { echo "Name the tag like v1.0.1, not $1" >&2; exit 1; }
header=$PWD/components/bc_core/include/bc_version.h
before=$(cat "$header")
trap 'printf "%s\n" "$before" >"$header"' EXIT
sed -i "s/^#define BC_FW_VERSION \".*\"/#define BC_FW_VERSION \"$version\"/" "$header"
tools/build.sh
rm -rf dist/release
mkdir -p dist/release
for rev in rev1 rev3; do
  cp "dist/aux-board-$rev.bin" "dist/release/backchatter-board-$version-$rev.bin"
done
cd dist/release
sha256sum -- *.bin | tee "backchatter-board-$version-SHA256SUMS"
