# Backchatter aux board firmware

Turns a Waveshare ESP32-P4-NANO into Backchatter's add-on board. The phone
plugs into the board's USB-C port, tells it what to do, and gets live status
and captured frames back.

**Nothing here has run on a real board yet.** See [What is tested](#what-is-tested).

| Tool | What it does |
|---|---|
| Wi-Fi survey | Hops 2.4 GHz channels and lists networks |
| Wi-Fi capture | Streams every frame to or from one chosen network, ready for PCAP |
| Zigbee and Thread survey | Lists networks on channels 11 to 26 |
| Zigbee and Thread capture | Streams one chosen network, ready for PCAP |
| USB policy test | Poses as a keyboard, drive or serial port with IDs you pick, and reports whether your computer allowed it |

## Limits

- The P4 chip has no radio. All radio work happens on the board's second chip,
  an ESP32-C6, which listens to one channel at a time.
- 2.4 GHz only. No 5 GHz Wi-Fi.
- No 433 MHz. That needs an RTL-SDR dongle, as planned in the report.
- It cannot follow a Bluetooth connection. That needs the nRF52840 dongle.
- Encrypted frames stay encrypted.
- The USB-C port is a serial bridge, so it cannot pose as other devices. The USB
  test uses a second cable on the header pins.
- The phone link carries about 90 KB/s at the default speed. On a busy network
  frames are dropped, and `link.lost` counts them. `link.baud` raises the speed.

## Guardrails built into the board

These hold even if the app misbehaves.

- Every tool is locked until the app opens the Lab, for at most 15 minutes.
- The board locks itself after 10 seconds of silence from the phone.
- A capture needs one named target. There is no "capture everything".
- Receive only. Our radio code calls no function that sends a frame, and the
  build fails if one is linked in. Espressif's closed Wi-Fi library does contain
  its own sending code, which is never started.
- The test keyboard can type one fixed line, `BACKCHATTER USB TEST`, without Enter.
- The test drive is read-only.

## USB test cable

Cut a USB cable, or use a USB breakout, and connect it to the header:

| Cable | Header |
|---|---|
| D- (white) | GPIO26 |
| D+ (green) | GPIO27 |
| Ground (black) | GND |
| 5 V (red) | **leave unconnected** |

The phone already powers the board. Connecting the computer's 5 V as well would
tie two power supplies together. The same applies to the USB-A socket, which is
why this firmware does not use it.

## Build

Needs ESP-IDF 5.5 (built with v5.5.7) with the `esp32p4` and `esp32c6` tools.

```sh
. $IDF_PATH/export.sh
tools/build.sh
```

The results land in `dist/`. There are two board images, because P4 chips before
v3.0 and from v3.0 need different builds. `flash.sh` reads the chip and picks.

## Install

1. Connect the board's USB-C port to a computer and run `tools/flash.sh /dev/ttyACM0`.
   This replaces what is on the main chip.
2. Update the radio chip: `tools/bcctl.py /dev/ttyACM0 radio.update`. This goes over
   the board's internal link, using the factory radio firmware.

If step 2 fails, the radio chip has to be flashed by wire, with a 3.3 V serial
adapter on the header pins `C6_U0TXD`, `C6_U0RXD` and GND, and `C6_IO9` held to
ground during reset. Use the command that `idf.py build` prints in `radio/`.

## Use it from a computer

```sh
tools/bcctl.py /dev/ttyACM0 hello
tools/bcctl.py /dev/ttyACM0 wifi.survey --for 20
tools/bcctl.py /dev/ttyACM0 wifi.capture bssid=02:00:00:aa:00:01 channel=6 --for 30 --pcap home.pcap
```

## Simulator

`make sim` builds `out/bcsim`, a pretend board on a pseudo serial port. It runs the
same protocol code as the firmware against invented traffic. Use it to build the
app without hardware. `--radio outdated`, `--host block` and friends show the
unhappy paths.

## What is tested

- **Compiled for the real chips:** both P4 images and the C6 image.
- **Tested on a computer** (`make test`): framing, command handling, the Lab lock,
  the radio parsers, and the whole protocol between the simulator and a separate
  Python client. The parsers are fuzzed with memory checks on.
- **Never run:** everything that touches hardware. That is the serial port, the link
  between the two chips, radio reception, the radio update and the USB test.

First things to check on the board, in order:

1. `hello` answers, and `radio.state` is `outdated`, which means the two chips talk.
2. `radio.update` finishes and `radio.state` becomes `ready`.
3. `wifi.survey` lists your own network.
4. The phone can power the board.
5. `usb.test` is seen by a computer.

## Layout

| Folder | Contents |
|---|---|
| `PROTOCOL.md` | the message format between phone and board |
| `aux-board/` | main chip (P4): phone link, USB test, radio link |
| `radio/` | radio chip (C6): listening |
| `components/bc_core` | framing and radio parsers, shared by both chips |
| `components/bc_ctl` | commands, Lab lock, jobs and events |
| `sim/`, `tests/`, `tools/` | simulator, tests, build and flash scripts |
