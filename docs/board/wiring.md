# Wire the reader and the display

Both parts are optional. The board finds them when they are plugged in, and everything else works without them.

!!! danger "3.3 V only, and unplug the board first"

    5 V damages the reader and the board. Go by the names printed on the boards, and check every wire before you connect power.

The pin numbers come from [a published pin list](https://www.espboards.dev/esp32/waveshare-esp32-p4-nano/). P1 is the header with the SDA and SCL pins. The reader works on a real board wired like this. The one display connected so far wasn't found, and nobody knows yet whether the display or the wiring is at fault.

## RC522 reader

For MIFARE Classic, Ultralight and NTAG tags at 13.56 MHz.

| Reader | Nano | Header pin |
|---|---|---|
| SDA | GPIO20 | P1-13 |
| SCK | GPIO21 | P1-15 |
| MOSI | GPIO22 | P1-16 |
| MISO | GPIO32 | P1-23 |
| IRQ | Leave open | |
| GND | GND | P1-14 |
| RST | GPIO33 | P1-24 |
| 3.3V | 3V3 | P1-17 |

## HW-787AB display

A small screen with a knob and two buttons.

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

Turn the knob to choose. **CONFIRM** starts or stops, and **BACK** goes back. The display can start scans only while the Lab is open.

- **Shifted picture, with noise at one edge:** the display has the other common chip. Run `tools/bcctl.py /dev/ttyACM0 display.chip chip=sh1106`.
- **Knob turns the wrong way:** swap the wires on GPIO4 and GPIO5.

## Check it

In the app, **Aux board** shows both parts under **On its pins**. From a computer, `tools/bcctl.py /dev/ttyACM0 hello` lists what the board found under `parts`. `null` means that the part isn't there.

## USB test cable

The USB rules test uses the board's **USB-A socket**. The USB-C port can't do it, because it leads to the serial chip.

Take a USB-A to USB-A cable and **cut its red (5 V) wire**. White, green and black stay connected. Plug one end into the socket and the other into the computer under test, then start the test.

!!! danger "Never use the cable with its red wire intact"

    The socket always puts out 5 V, and the firmware can't turn that off. With the red wire connected, the board pushes power into the computer's port.

In the app, choose **USB-A socket** for this cable. It needs the firmware of version 1.0.1. The app starts with **Header pins**, while commands from a computer start with the socket.

Without such a cable, use the header pins. From a computer, add `port=pins`:

| Cable | Header |
|---|---|
| D- (white) | GPIO26 |
| D+ (green) | GPIO27 |
| Ground (black) | GND |
| 5 V (red) | Leave unconnected |
