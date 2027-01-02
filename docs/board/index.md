# The add-on board

A [Waveshare ESP32-P4-NANO](https://www.waveshare.com/esp32-p4-nano.htm) on the phone's USB-C port does what Android doesn't allow. It hears and sends raw radio frames, and it can pose as a USB device.

!!! warning "Only partly tried on a real board"

    On one real board, these work: the radio update, the Wi-Fi and Bluetooth scans, reading a MIFARE Classic card, writing text to it, and recording raw samples. Nobody has checked yet whether the samples show real signals. Capture, monitor mode, sending, reading a Bluetooth device, Zigbee, the live spectrum, copying a whole card and the USB test haven't been tried on one. The display wasn't found when it was connected.

| Tool | What it does |
|---|---|
| Wi-Fi networks | Lists networks on the 2.4 GHz channels, and records every frame to or from one you name |
| Wi-Fi devices | Lists phones and gadgets, the network each uses, and the networks they ask for |
| Monitor mode | Records everything on one or more channels |
| Send packets | Sends probes, test beacons and your own frames, and records the answers |
| Zigbee and Thread | Lists networks on channels 11 to 26, and records one you name |
| Bluetooth LE | Finds devices, lists what one offers, and sends a broadcast of your own |
| RFID cards | Finds, reads and writes 13.56 MHz tags. Needs an [RC522 reader](wiring.md#rc522-reader) |
| Spectrum | Shows signal strength around 2.4 GHz, or records raw samples. Experimental |
| USB rules test | Poses as a keyboard, drive or serial port, and reports whether your computer allowed it. Needs a [changed cable](wiring.md#usb-test-cable) |

In the app, open **Tools**, then **Aux board**. It is in the Lab, so it asks for your fingerprint first. Wi-Fi devices, monitor mode, sending, Bluetooth, RFID cards and the spectrum need version 1.0.1 of both the app and the firmware. All tools also run [from a computer](computer.md).

Start with [Flash the board](flash.md). The reader and a [small display with a knob](wiring.md#hw-787ab-display) are optional. Captured frames are saved as PCAP, so they open in Wireshark.

**On its pins**, on the same page, shows whether the reader and the display are plugged in. A job you start with the display's knob shows in the app too.

## Live serial

**Live serial**, on the same page, shows every message as it arrives: decoded, as hex, binary or text. Tap a line to see its fields and bytes.

- **Commands:** type them as in `wifi.survey channels=[1,6]`. The app asks first before anything that sends, writes, poses as a USB device or updates the radio chip.
- **If the board doesn't answer:** **Just listen** opens the port at 115200 baud and shows what the chip prints. The menu also has 921600 baud and **Restart the board**.
- **Copy and Save** leave out card keys and contents. Names of networks and devices can still be in there.

On a computer, the [flasher page](flash.md#live-view) has a similar view. Neither has run on a real board yet.

## What it refuses

The board enforces these itself, whatever the app or computer asks for.

- **Time:** tools work for at most 15 minutes after you unlock them. After 10 seconds without the phone or computer, the board locks itself.
- **Wi-Fi sending:** frames always carry the board's own address as sender. Frames that disconnect devices, move them to another channel or tell them to stay quiet are refused. The limit is 50 frames a second, for a minute. Apart from probes and beacons, a frame needs one named receiver.
- **Bluetooth:** it never pairs and never writes to a device. Broadcasts that open pairing windows on other people's devices are refused.
- **Zigbee, Thread and raw samples:** receive only.
- **Tags:** it writes only to the tag whose ID you name. The block with the ID, lock pages and password pages are refused.
- **USB rules test:** the keyboard types one fixed line, `BACKCHATTER USB TEST`, and never presses Enter. The drive is read-only.

## What it can't do

- No 5 GHz Wi-Fi and no 433 MHz.
- No following of a Bluetooth connection between two other devices. Devices that only use the newer extended broadcasts aren't found.
- It does one radio job at a time, on one channel at a time.
- It doesn't break unknown tag keys. It names bank and transit cards, but never reads them.
- The spectrum covers 1.95 to 2.85 GHz, in short snapshots with gaps.
- Encrypted frames stay encrypted, except in a [capture of a Wi-Fi network whose password you enter](../methods/hardware.md#decrypting-a-wi-fi-capture).
- On a busy network, frames get lost. `link.lost` counts those the USB link couldn't carry, and `lost_radio` those the radio missed. Sign-in (EAPOL) frames go first.

Use it only on networks, devices and tags that are yours or that you may test. The monitor hears everyone in range.
