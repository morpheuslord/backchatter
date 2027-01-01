#!/usr/bin/env bash
# Fetches the pinned third-party sources into firmware/deps.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p deps
get() { # name url commit
  [ "$(git -C "deps/$1" rev-parse HEAD 2>/dev/null)" = "$3" ] && [ -f "deps/$1/.complete" ] && return
  rm -rf "deps/$1"
  git init -q "deps/$1"
  git -C "deps/$1" fetch -q --depth 1 "$2" "$3"
  git -C "deps/$1" checkout -q FETCH_HEAD
  git -C "deps/$1" submodule update -q --init --recursive --depth 1
  touch "deps/$1/.complete"
}
get esp_hosted https://github.com/espressif/esp-hosted-mcu fe99f6abaf8a7245d6fce09d7403f562dd13a94e
get tinyusb https://github.com/espressif/tinyusb 6979667e71b682ffaae8b924b9e092d15bf0f073
