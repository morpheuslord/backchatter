# Backchatter aux board firmware

Turns a Waveshare ESP32-P4-NANO into Backchatter's add-on board. The phone
plugs into the board's USB-C port, tells it what to do, and gets live status
and captured frames back.

**On a real board, the connection, reading a card with the RC522, the radio update, the Wi-Fi and Bluetooth scans and recording radio samples have been seen working so far.** See [What is tested](#what-is-tested).

| Tool | What it does |
|---|---|
| Wi-Fi survey | Hops 2.4 GHz channels and lists networks |
| Wi-Fi devices | Lists phones, laptops and gadgets, the network each one uses, and the networks it asks for |
| Wi-Fi capture | Streams every frame to or from one chosen network, ready for PCAP |
| Wi-Fi monitor | Streams everything on one channel or a list of channels, sorted by kind if you like |
| Wi-Fi sending | Sends probes, test beacons and frames you wrote yourself, and captures the answers |
| Zigbee and Thread survey | Lists networks on channels 11 to 26 |
| Zigbee and Thread capture | Streams one chosen network, ready for PCAP |
| Bluetooth LE scan | Lists devices, and what they say about themselves |
| Bluetooth LE reading | Connects to one device and lists its services, characteristics and readable values |
| Bluetooth LE broadcast | Sends a broadcast of your own |
| RFID | Finds, reads and writes MIFARE Classic, Ultralight and NTAG tags at 13.56 MHz. Needs an RC522 reader |
| Radio spectrum | Shows the strength of every signal around 2.4 GHz, or records raw samples. Experimental |
| USB policy test | Poses as a keyboard, drive or serial port with IDs you pick, and reports whether your computer allowed it |

## Wiring

Both modules are optional. The board finds them when they are plugged in, and
everything else works without them. **Unplug the board first. Use 3.3 V, never
5 V:** 5 V damages the reader and the board. Go by the names printed on the
boards. The pin numbers are from
[a published pin list](https://www.espboards.dev/esp32/waveshare-esp32-p4-nano/),
where P1 is the header with the SDA and SCL pins.

RC522 reader:

| Reader | Nano | Header pin |
|---|---|---|
| SDA | GPIO20 | P1-13 |
| SCK | GPIO21 | P1-15 |
| MOSI | GPIO22 | P1-16 |
| MISO | GPIO32 | P1-23 |
| IRQ | leave open | |
| GND | GND | P1-14 |
| RST | GPIO33 | P1-24 |
| 3.3V | 3V3 | P1-17 |

HW-787AB display:

| Display | Nano | Header pin |
|---|---|---|
| CONFIRM (CON) | GPIO2 | P2-11 |
| OLED_SDA (SDA) | GPIO7 (SDA) | P1-3 |
| OLED_SCL (SCL) | GPIO8 (SCL) | P1-5 |
| ENCODER_PUSH (PSH) | GPIO23 | P1-7 |
| ENCODER_A (TRA) | GPIO4 | P1-12 |
| ENCODER_B (TRB) | GPIO5 | P1-11 |
| BACK (BAK) | GPIO3 | P2-9 |
| GND | GND | P1-9 |
| 3V3 (VCC) | 3V3 | P1-1 |

If the picture is shifted by two dots, with noise at one edge, the display has
the other common chip: `tools/bcctl.py PORT display.chip chip=sh1106`. If the
knob turns the wrong way, swap the wires on GPIO4 and GPIO5.

On the display, turn the knob to choose, press CONFIRM to start or stop, BACK to
go back. It can start the scans, but only while the phone has the Lab open.

## Limits

- The P4 chip has no radio. All radio work happens on the board's second chip,
  an ESP32-C6. It does one thing at a time, on one channel at a time.
- 2.4 GHz only. No 5 GHz Wi-Fi.
- No 433 MHz. That needs a separate SDR module, which a later version can add.
- It cannot follow a Bluetooth connection between two other devices.
- Bluetooth finds devices that broadcast in the classic LE way, not those that
  only use the newer extended broadcasts.
- The spectrum covers 1.95 to 2.85 GHz, up to about 54 MHz at once, in snapshots
  of up to 16,380 samples with gaps in between. It only receives. It uses a part of the chip
  that Espressif doesn't document, found by the
  [ESP-SDR](https://github.com/ESPARGOS/esp-sdr) project.
- RFID tries the keys you give it and the usual factory keys. It does not break
  unknown keys. It only names bank, transit and other cards with a processor, and
  never reads them.
- Encrypted frames stay encrypted.
- The USB-C port is a serial bridge, so it cannot pose as other devices. The USB
  test uses a second cable on the header pins.
- The phone link carries about 90 KB/s at the default speed. On a busy network
  frames are dropped, and `link.lost` counts them. `link.baud` raises the speed.

## Guardrails built into the board

These hold even if the app misbehaves.

- Every tool is locked until the app opens the Lab, for at most 15 minutes.
- The board locks itself after 10 seconds of silence from the phone.
- Only test networks, devices and tags you own or are allowed to test. Monitor
  mode hears everyone in range, so the choice of place is yours.
- Wi-Fi frames always carry the board's own address as sender. Frames that
  disconnect devices, move them to another channel, tell them to stay quiet or
  reserve air time are refused. At most 50 frames a second, for a minute.
- Apart from probes and beacons, a frame must be addressed to one named device.
- Bluetooth never pairs and never writes to a device. Broadcasts that open
  pairing windows on other people's phones and computers are refused.
- Zigbee, Thread and raw radio samples are receive only.
- Both chips check what may be sent. The build fails if our code on the radio
  chip starts using functions that join networks, pair or write to devices.
- A tag is written only if its ID is the one you named. The block with the ID,
  lock and password pages, and settings that would ruin a sector are refused.
- The test keyboard can type one fixed line, `BACKCHATTER USB TEST`, without Enter.
- The test drive is read-only.

## USB test cable

The test uses the board's **USB-A socket**. The USB-C port can't do it: it leads
to a serial chip, not to the main chip.

Use a USB-A to USB-A cable with its **red (5 V) wire cut**. Leave white, green
and black connected. Plug one end into the socket and the other into the
computer under test, then start the test.

**Never use an A-to-A cable with the red wire intact.** The socket always puts
out 5 V and the firmware can't switch that off, so the board would push power into
the computer's port. Its power switch (DIO7003, according to Waveshare's
circuit diagrams) only stops current flowing back in, and only once the
computer's side is about 0.2 V higher. It does not stop current flowing out.

Without such a cable, use the header pins and start the test with `port=pins`:

| Cable | Header |
|---|---|
| D- (white) | GPIO26 |
| D+ (green) | GPIO27 |
| Ground (black) | GND |
| 5 V (red) | **leave unconnected** |

## Build

Needs ESP-IDF 5.5 (built with v5.5.7) with the `esp32p4` and `esp32c6` tools.

```sh
. $IDF_PATH/export.sh
tools/build.sh
```

Every GitHub release has both files, built from that release's source by
`tools/release.sh`. The results of your own build land in `dist/`. There are two board images, because P4 chips before
v3.0 and from v3.0 need different builds. `flash.sh` reads the chip and picks.
If you write a file with `esptool` yourself, check the chip version in its output first: `rev3.bin` is for v3.0 and newer,
`rev1.bin` for older chips. `esptool` doesn't notice the wrong one, and the board then restarts forever. A start-up text
with `eco5` or higher means v3.0 or newer.

## Install

1. Connect the board's USB-C port to a computer and run `tools/flash.sh /dev/ttyACM0`.
   This replaces what is on the main chip. The
   [docs site](https://morpheuslord.github.io/backchatter/board/flash/) can do it from the browser.
2. Update the radio chip, after every update of the main chip too: `tools/bcctl.py /dev/ttyACM0 radio.update`. This goes over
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
  the radio parsers, the rules for sending, the RC522 driver against a pretend reader
  and pretend tags, the display's screens, the spectrum calculation, and the whole protocol between the simulator and a separate
  Python client. The parsers are fuzzed with memory checks on.
- **On a real Nano (2 January 2027):** the serial port, the RC522 (it read a whole
  MIFARE Classic card), the link between the two chips, the radio update, the
  Wi-Fi and Bluetooth scans, and recording radio samples. Whether the samples show real signals is not checked.
- **Never seen working on a board:** Wi-Fi capture, monitor mode, all sending,
  reading a Bluetooth device, Zigbee, the live spectrum, writing to cards, the display and
  the USB test.

First things to check on the board, in order:

1. `hello` answers, and after up to 15 seconds `radio.state` is `outdated`, which means the
   two chips talk. If it is `offline`, `tools/bcctl.py PORT log --for 40` shows where the link stops.
2. `radio.update` finishes and `radio.state` becomes `ready`.
3. `wifi.survey` lists your own network.
4. `hello` shows the reader and the display under `parts`, if you wired them.
5. `rfid.read` lists your own card.
6. `ble.scan`, then `wifi.send kind=probe channel=6`, show answers.
7. `sdr.spectrum center_hz=2440000000` shows your Wi-Fi network as a hill. This is the
   one most likely to need work.
8. The phone can power the board with both modules on it.
9. `usb.test` is seen by a computer.

## Layout

| Folder | Contents |
|---|---|
| `PROTOCOL.md` | the message format between phone and board |
| `aux-board/` | main chip (P4): phone link, RFID reader, display, USB test, radio link |
| `radio/` | radio chip (C6): Wi-Fi, Zigbee, Bluetooth, raw samples |
| `components/bc_core` | framing and radio parsers, shared by both chips |
| `components/bc_ctl` | commands, Lab lock, jobs and events |
| `components/bc_rfid` | RC522 driver and tags |
| `components/bc_sdr` | spectrum from raw samples, from any source |
| `components/bc_ui` | the display's screens, knob and buttons |
| `sim/`, `tests/`, `tools/` | simulator, tests, build and flash scripts |
