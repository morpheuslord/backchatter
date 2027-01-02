# Flash the board

!!! warning "Not tried on a real board yet"

    The firmware and this page passed their tests with a simulated board only. Writing replaces what is on the main chip.

## From the browser

Connect the board's USB-C port to your computer or Android phone.

<div id="flasher" class="flasher"><p>The flasher needs JavaScript and a <a href="#which-browsers-work">browser that can reach the board</a>.</p></div>
<script type="module" src="../../assets/js/flasher.js"></script>

1. Press **Connect the board** and pick it in the list. Its name contains `USB` and often `1a86`.
2. The page reads the chip and picks the matching file. Chips before version 3.0 need a different one from newer chips. If none fits, nothing is written.
3. Press **Write the firmware**. Afterwards, the page compares the board's memory with the file.
4. Press **Update the radio chip**. All radio work runs on this second chip, so do this after every update.

If the board doesn't answer, hold **BOOT**, press and release **RESET**, let go of **BOOT**, and connect again.

The files come from the newest release. You can also choose a `.bin` file from your disk. The page sends nothing anywhere except to the board.

### Which browsers work

| Device | Browser |
|---|---|
| Windows, macOS, Linux | Chrome, Edge, Opera, or Firefox 151 and newer |
| Android | Chrome. Close Backchatter first, because only one app can use the board |
| iPhone and iPad | None |

On Linux, your user needs access to serial ports. On Ubuntu and Debian, that is the group `dialout`.

## From source

You need [ESP-IDF 5.5](https://docs.espressif.com/projects/esp-idf/en/v5.5/esp32p4/get-started/index.html) with the `esp32p4` and `esp32c6` tools. The firmware was built with v5.5.7.

```sh
cd firmware
. $IDF_PATH/export.sh
tools/build.sh
```

The images land in `dist/`. The flash script reads the chip and picks the right one:

```sh
tools/flash.sh /dev/ttyACM0
pip install pyserial
tools/bcctl.py /dev/ttyACM0 radio.update
```

The last command updates the radio chip through the board's internal link.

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
