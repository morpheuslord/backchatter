# Flash the board

You need the board, a USB-C cable, and [ESP-IDF 5.5](https://docs.espressif.com/projects/esp-idf/en/v5.5/esp32p4/get-started/index.html) with the `esp32p4` and `esp32c6` tools. The firmware was built with v5.5.7.

!!! warning "You would be the first"

    Nobody has flashed this firmware yet. It replaces what is on the main chip.

## Build

```sh
cd firmware
. $IDF_PATH/export.sh
tools/build.sh
```

The images land in `dist/`. P4 chips before version 3.0 need a different image from newer ones. The flash script reads the chip and picks.

## Flash

```sh
tools/flash.sh /dev/ttyACM0
pip install pyserial
tools/bcctl.py /dev/ttyACM0 radio.update
```

The last command updates the second chip, which has the radios, through the board's internal link.

## Check it

1. `tools/bcctl.py /dev/ttyACM0 hello` answers. Before the radio update, `radio.state` is `outdated`, which means the two chips can talk.
2. After the update, `radio.state` is `ready`.
3. `tools/bcctl.py /dev/ttyACM0 wifi.survey --for 20` lists your own network.

If the radio update fails, the radio chip has to be flashed by wire. The [firmware README](https://github.com/morpheuslord/backchatter/blob/main/firmware/README.md#install) says how.

## Cable for the USB test

The USB-C port is taken by the phone, so the test uses a second cable on the header pins.

| Cable | Header |
|---|---|
| D- (white) | GPIO26 |
| D+ (green) | GPIO27 |
| Ground (black) | GND |
| 5 V (red) | Leave unconnected |

!!! danger "Leave the red wire off"

    The phone already powers the board. Connecting the computer's 5 V would tie two power supplies together.
