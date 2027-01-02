# The add-on board

A [Waveshare ESP32-P4-NANO](https://www.waveshare.com/esp32-p4-nano.htm) on the phone's USB-C port does what Android doesn't allow. It hears and sends raw radio frames, and it can pose as a USB device.

!!! warning "Never run on a real board"

    The firmware compiles for both chips and passes its tests in a simulator. Nothing that touches hardware has been tried.

| Tool | What it does | Runs from |
|---|---|---|
| Wi-Fi survey | Lists networks on the 2.4 GHz channels | App, computer |
| Wi-Fi capture | Records every frame to or from one network you name | App, computer |
| Wi-Fi devices | Lists phones and gadgets, the network each uses, and the networks they ask for | Computer |
| Wi-Fi monitor | Records everything on one or more channels | Computer |
| Wi-Fi sending | Sends probes, test beacons and your own frames, and records the answers | Computer |
| Zigbee and Thread survey, capture | Lists networks on channels 11 to 26, and records one you name | App, computer |
| Bluetooth LE | Finds devices, lists what one offers, and sends a broadcast of your own | Computer |
| RFID | Finds, reads and writes 13.56 MHz tags. Needs an [RC522 reader](wiring.md#rc522-reader) | Computer |
| Radio spectrum | Shows signal strength around 2.4 GHz, or records raw samples. Experimental | Computer |
| USB policy test | Poses as a keyboard, drive or serial port, and reports whether your computer allowed it | App, computer |

In the app, the board is under **Tools**, in the Lab. The tools marked **Computer** are new in firmware 1.0.1. They run [from a computer](computer.md) until the app has pages for them.

Start with [Flash the board](flash.md). The reader and a [small display with a knob](wiring.md#hw-787ab-display) are optional. Captured frames are saved as PCAP, so they open in Wireshark.

## What it refuses

The board enforces these itself, whatever the app or computer asks for.

- **Time:** tools work for at most 15 minutes after you unlock them. After 10 seconds without the phone or computer, the board locks itself.
- **Wi-Fi sending:** frames always carry the board's own address as sender. Frames that disconnect devices, move them to another channel or tell them to stay quiet are refused. The limit is 50 frames a second, for a minute. Apart from probes and beacons, a frame needs one named receiver.
- **Bluetooth:** it never pairs and never writes to a device. Broadcasts that open pairing windows on other people's devices are refused.
- **Zigbee, Thread and raw samples:** receive only.
- **Tags:** it writes only to the tag whose ID you name. The block with the ID, lock pages and password pages are refused.
- **USB test:** the keyboard types one fixed line, `BACKCHATTER USB TEST`, and never presses Enter. The drive is read-only.

## What it can't do

- No 5 GHz Wi-Fi and no 433 MHz.
- No following of a Bluetooth connection between two other devices. Devices that only use the newer extended broadcasts aren't found.
- It does one radio job at a time, on one channel at a time.
- It doesn't break unknown tag keys. It names bank and transit cards, but never reads them.
- The spectrum covers 1.95 to 2.85 GHz, in short snapshots with gaps.
- Encrypted frames stay encrypted.
- On a busy network, frames get lost. `link.lost` counts those the USB link couldn't carry, and `lost_radio` those the radio missed.

Use it only on networks, devices and tags that are yours or that you may test. The monitor hears everyone in range.
