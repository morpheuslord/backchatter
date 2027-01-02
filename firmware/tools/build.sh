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

# The radio chip may send checked Wi-Fi frames and Bluetooth broadcasts, and ask
# one named Bluetooth device what it offers. Our code must not reach for more:
# joining networks, writing to devices, pairing, sending Zigbee or test tones.
if find radio/build/esp-idf/main -name '*.obj' -exec riscv32-esp-elf-nm -u {} + | grep -E ' U (esp_wifi_connect|esp_wifi_scan_start|esp_wifi_set_mac|esp_now_send|esp_ieee802154_transmit.*|ble_gattc_(write|signed).*|ble_gap_(security|pair).*|ble_sm_.*|(ram_|phy_)?start_tx_tone.*|phy_tx_.*)$'; then
  echo "The radio firmware reaches for something it must not do" >&2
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

# Each image must carry the chip versions it is meant for, in the bootloader and
# the app: whoever flashes it relies on that.
python3 - <<'PY'
import struct
for name, low, high in (("rev1", 0, 299), ("rev3", 300, 399)):
    data = open(f"dist/aux-board-{name}.bin", "rb").read()
    for at in (0x2000, 0x10000):
        magic, chip, least, most = data[at], *struct.unpack_from("<H", data, at + 12), *struct.unpack_from("<HH", data, at + 15)
        if magic != 0xE9 or chip != 18 or not low <= least <= most <= high:
            raise SystemExit(f"{name} at {at:#x}: chip {chip}, versions {least} to {most}")
        print(f"{name} at {at:#x}: for chip versions {least / 100} to {most / 100}")
PY
