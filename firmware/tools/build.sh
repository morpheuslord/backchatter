#!/usr/bin/env bash
# Builds everything into firmware/dist. Needs ESP-IDF 5.5 in the environment
# (". $IDF_PATH/export.sh", with the esp32p4 and esp32c6 tools installed).
set -euo pipefail
cd "$(dirname "$0")/.."
export IDF_COMPONENT_MANAGER=0 # every dependency is pinned in fetch_deps.sh
command -v idf.py >/dev/null || { echo "Run '. \$IDF_PATH/export.sh' first" >&2; exit 1; }
tools/fetch_deps.sh
version=$(sed -n 's/^#define BC_FW_VERSION "\(.*\)"/\1/p' components/bc_core/include/bc_version.h)
mkdir -p dist

build() { # project build-dir target defaults
  echo "Building $1 ($2)"
  (cd "$1" && idf.py -B "$2" -D SDKCONFIG="$2/sdkconfig" -D SDKCONFIG_DEFAULTS="$4" -D IDF_TARGET="$3" build) \
    >"dist/$1-$2.log" 2>&1 || { grep -E "error|Error" "dist/$1-$2.log" | head -20; tail -5 "dist/$1-$2.log"; exit 1; }
}
build radio build esp32c6 sdkconfig.defaults & a=$!
build aux-board build-rev1 esp32p4 "sdkconfig.defaults;sdkconfig.rev1" & b=$!
build aux-board build-rev3 esp32p4 "sdkconfig.defaults;sdkconfig.rev3" & c=$!
wait $a && wait $b && wait $c

# The radio chip only listens. Fail if anything that sends, joins or scans got in.
if riscv32-esp-elf-nm radio/build/backchatter_radio.elf | grep -E ' T (esp_wifi_80211_tx|esp_wifi_connect|esp_wifi_scan_start|esp_now_send|esp_ieee802154_transmit(_at)?|esp_ble_.*|ble_gap_.*)$'; then
  echo "The radio firmware links a transmit function" >&2
  exit 1
fi

python3 tools/pack_radio.py radio/build/backchatter_radio.bin dist/radio_fw.bin "$version"
for rev in rev1 rev3; do
  python3 -m esptool --chip esp32p4 merge_bin -o "dist/aux-board-$rev.bin" --flash_mode dio --flash_freq 80m --flash_size 16MB \
    0x2000 "aux-board/build-$rev/bootloader/bootloader.bin" \
    0x8000 "aux-board/build-$rev/partition_table/partition-table.bin" \
    0x10000 "aux-board/build-$rev/backchatter_aux.bin" \
    0x310000 dist/radio_fw.bin >/dev/null
done
(cd dist && sha256sum ./*.bin | tee SHA256SUMS)
