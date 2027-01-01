#!/usr/bin/env bash
# Writes the firmware to a board: tools/flash.sh /dev/ttyACM0
# Erases what is on the main chip. The radio chip is updated afterwards, with
# the radio.update command.
set -euo pipefail
cd "$(dirname "$0")/../dist"
port=${1:?usage: flash.sh PORT}
info=$(python3 -m esptool --chip esp32p4 -p "$port" chip_id)
rev=$(sed -nE 's/.*revision v([0-9]+)\..*/\1/p' <<<"$info" | head -1)
[ -n "$rev" ] || { echo "$info"; echo "Could not read the chip revision" >&2; exit 1; }
[ "$rev" -ge 3 ] && image=aux-board-rev3.bin || image=aux-board-rev1.bin
echo "Chip revision v$rev.x, writing $image"
python3 -m esptool --chip esp32p4 -p "$port" -b 921600 write_flash 0x0 "$image"
