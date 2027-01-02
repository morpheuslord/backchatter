# The add-on board

A [Waveshare ESP32-P4-NANO](https://www.waveshare.com/esp32-p4-nano.htm) on the phone's USB-C port does what Android doesn't allow: it hears raw radio frames and can pose as a USB device.

!!! warning "Never run on a real board"

    The firmware compiles for both chips and passes its tests in a simulator. Radio reception, the USB test and the link to the phone have not been tried on hardware. In the app, the board is under **Tools**, in the Lab.

| Tool | What it does |
|---|---|
| Wi-Fi survey | Hops through the 2.4 GHz channels and lists networks |
| Wi-Fi capture | Records every frame to or from one network you name |
| Zigbee and Thread survey | Lists networks on channels 11 to 26 |
| Zigbee and Thread capture | Records one network you name |
| USB policy test | Poses as a keyboard, drive or serial port, and reports whether your computer allowed it |

Captures are saved as PCAP, so they open in Wireshark.

You can [flash the board from your browser](flash.md).

## What it refuses

The board enforces these itself, whatever the app asks for.

- It receives only. The build fails if a function that sends a frame is linked in.
- A capture needs one named network.
- Tools work for at most 15 minutes after you unlock them. After 10 seconds without the phone, the board locks itself.
- The test keyboard types one fixed line, `BACKCHATTER USB TEST`, and never presses Enter.
- The test drive is read-only.

## What it can't do

- No 5 GHz Wi-Fi, no 433 MHz, and no following of Bluetooth connections.
- It listens to one channel at a time.
- Encrypted frames stay encrypted.
- On a busy network, frames get lost. `link.lost` counts those the USB link couldn't carry, and `lost_radio` those the radio missed.

Capture only networks you own or may test.
