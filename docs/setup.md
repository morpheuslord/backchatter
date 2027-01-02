# Set up everything

This page lists what the whole system needs and the order to build it in. Only the app is required. The server and the board each work without the other, and you can add them later.

## What to get

### The phone

| You need | Details |
|---|---|
| Android phone | **Required.** Android 12 or newer, 64-bit ARM |
| Screen lock | Required for decrypting, the Lab, and signing in to the server with the phone |
| USB-C port that can power a device (USB host, or OTG) | Only for the board |
| NFC | Only to read and write tags with the phone itself |
| Root | Not needed. It adds [one option](app/decryption.md#on-a-rooted-phone), which has never run on a rooted phone |

### The server (optional)

| You need | Details |
|---|---|
| Linux machine that stays on | Intel or AMD. The containers also exist for ARM, but nobody has tried them there |
| Docker Engine 25 or newer, with Compose | [Install Docker](https://docs.docker.com/engine/install/) |
| Disk space | Whole packets take up to 20 GB, if you turn them on. Everything else comes on top and grows over time |
| A domain at Cloudflare | Passkeys need a name, and the first setup works only there |
| A Cloudflare account with a [Tunnel](https://developers.cloudflare.com/tunnel/get-started/) | Brings the domain to your machine, with no open ports on your router |
| A browser that can use passkeys | On a computer or phone |

Extras for the server:

| Extra | What it needs |
|---|---|
| [AI analysis](server/ai.md) | Your own [Ollama](https://ollama.com), or an API key for Claude, OpenAI or Gemini |
| Tags at the server | A USB NFC reader for PC/SC. Not tried with a real reader |
| Encrypted backups | Nothing to buy. Keep the private key somewhere other than the server |

### The board (optional)

| Part | What for | Needed |
|---|---|---|
| [Waveshare ESP32-P4-NANO](https://www.waveshare.com/esp32-p4-nano.htm) | Wi-Fi, Bluetooth LE, Zigbee and Thread, spectrum | **Required** |
| USB-C data cable to the phone | Connects and powers the board | **Required** |
| USB cable from the computer to the board's USB-C port | Flashing. An Android phone with Chrome can do it too | If you flash from a computer |
| RC522 reader | RFID cards at 13.56 MHz | Optional |
| HW-787AB display with knob | Shows and starts scans. Hasn't worked on a real board yet | Optional |
| Jumper wires, and pins soldered to the reader or display if they came loose | Wiring either of them | With the reader or display |
| USB-A to USB-A cable with its **red wire cut** | The [USB rules test](board/wiring.md#usb-test-cable) | Optional |

!!! danger "Two things that can break hardware"

    The reader and the display take 3.3 V, never 5 V. And a USB-A to USB-A cable with its red wire intact pushes power into the computer's port.

### The computer

Most steps need only a browser. For flashing, use Chrome, Edge, Opera or Firefox 151 and newer. [Commands from a terminal](board/computer.md) need Python 3 and `pyserial`.

## The order

Skip the parts you don't use.

1. **App:** [install it](app/index.md), and check its SHA-256 first. If Play Protect stops you, read [what to do about it](app/index.md#play-protect-blocks-the-install).
2. **Permissions:** turn on [Watch connections and the others](app/index.md#three-permissions).
3. **Certificate:** only if you want to read an app's traffic. [Create it in the app and install it in Android](app/decryption.md#decrypt-an-app).
4. **Tunnel:** create one at Cloudflare and keep its token, unless cloudflared already runs on your network.
5. **Server:** [set `DOMAIN`, start the containers, and point the tunnel to port 3333](server/install.md#start-it).
6. **Passkey:** [open your domain, enter the setup code, and save the recovery codes](server/sign-in.md#first-time).
7. **Pairing:** [add the phone under Devices](server/index.md#pair-your-phone) and compare the numbers on both screens.
8. **Backups:** [make a key](server/data.md#backups) and copy the backups to another machine.
9. **Extras:** [AI, your domain at home, NFC reader](server/install.md#extras).
10. **Board:** [flash it from the browser](board/flash.md). There are two files: `rev1` for chips before version 3.0, `rev3` for newer ones. The page reads the chip and picks the right one.
11. **Radio chip:** press **Update the radio chip** on the same page. Without it, no radio tool works.
12. **Wiring:** unplug the board, then [connect the reader and the display](board/wiring.md).
13. **Board and phone:** plug the board into the phone. In the app, open **Tools**, then **Aux board**.

## Check that it works

| Part | Try this | It works when |
|---|---|---|
| App | Open a website, then look at **Traffic** | Your browser shows up with that server |
| Decryption | Pick an app that **Readable apps** says accepts your certificate, and use it | The count of requests read goes up |
| Server | Open your domain | You can sign in with your passkey |
| Pairing | Open **Live** on the server and use the phone | New connections show up |
| Server at home | Open `https://192.168.1.5:3443`, with your machine's address | You can sign in with the phone, after the browser's [certificate warning](server/install.md#the-certificate-warning-at-home) |
| Backup | Look into the `backups` folder the next morning | A new file ending in `.tar.age` is there |
| Board | Open **Aux board** | The radio is ready, and the firmware version is shown |
| Radio | Run a Wi-Fi scan | Your own network is listed |
| Reader and display | Look at **On its pins** | Each connected part is listed |

If the board stays silent, the [live view](board/flash.md#live-view) shows what it sends.

## Not tried on real hardware

- Reading and writing tags with the phone's own NFC
- The option for rooted phones
- The map and history of cell towers, and the fingerprint check by the phone's key store
- The server on an ARM machine, its USB NFC reader, and AI analysis with a real model
- The board's Wi-Fi capture, monitor mode and sending, Zigbee, live spectrum, and USB rules test
- Copying a whole RFID card, and **Write anyway**
- Flashing from the browser. The firmware on the one real board was written with `esptool`
- The firmware file for chips before version 3.0

[Status](status.md) has the full list, and is the one to trust if the two differ.
