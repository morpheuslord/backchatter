# Flash the board

!!! warning "Only partly tried on a real board"

    The firmware of both chips has started on one real board. Radio tools haven't worked there yet. This page passed its tests with a simulated board only. Writing replaces what is on the main chip.

## From the browser

Connect the board's USB-C port to your computer or Android phone.

<div id="flasher" class="flasher"><p>The flasher needs JavaScript and a <a href="#which-browsers-work">browser that can reach the board</a>.</p></div>
<script type="module" src="../../assets/js/flasher.js"></script>

1. Press **Connect the board** and pick it in the list. Its name contains `USB` and often `1a86`.
2. The page reads the chip and picks the matching file. Chips before version 3.0 need a different one from newer chips. If none fits, nothing is written.
3. Press **Write the firmware**. Afterwards, the page compares the board's memory with the file.
4. Press **Update the radio chip**. All radio work runs on this second chip, so do this after every update. With its factory firmware, the radio chip takes about 15 seconds to start, and the page waits for it.

If the board doesn't answer, hold **BOOT**, press and release **RESET**, let go of **BOOT**, and connect again.

The files come from the newest release. You can also choose a `.bin` file from your disk. The page sends nothing anywhere except to the board.

### Live view

**Open the live view** connects to a board that already runs the firmware. It also opens by itself while you flash. It shows what the board sends, as it arrives.

- **Commands:** type `hello`, `radio.update` or `rfid.read`, and add options as `name=value`, such as `wifi.survey channels=[1,6,11]`. [All commands](../reference/phone-board.md#commands). A tool opens the board's 15-minute session by itself.
- **Hex and binary:** the list below the command line shows every message decoded, with its bytes beside each part. Radio frames are split into addresses, channel and signal.
- **Every message:** adds the status that comes every second, progress, and captured radio frames.
- **If the board doesn't answer:** anything that isn't a proper message shows as raw text, with unreadable bytes as `\x1f`. To see the chip's own start-up text, choose 115200 baud and press **Restart the board**.

**Copy** and **Save** take what you see, for a bug report. It can hold network names, addresses and card keys, so look through it first. Nothing leaves the page by itself.

!!! warning "The live view hasn't been tried on a real board yet"

Use the tools only on networks, devices and cards that are yours or that you may test. Press **Disconnect** before you use Backchatter or another program with the board.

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

In the live view, or from a computer:

1. `tools/bcctl.py /dev/ttyACM0 hello` answers. Before the radio update, `radio.state` is `starting` for up to 15 seconds, then `outdated`. That means the two chips can talk. If it is `offline`, `tools/bcctl.py /dev/ttyACM0 log --for 40` shows where the connection between them stops.
2. After the update, `radio.state` is `ready`.
3. `tools/bcctl.py /dev/ttyACM0 wifi.survey --for 20` lists your own network.

If the radio update fails, the radio chip has to be flashed by wire. The [firmware README](https://github.com/morpheuslord/backchatter/blob/main/firmware/README.md#install) says how.

The reader, the display and the cable for the USB test are on [Wire the reader and the display](wiring.md).
