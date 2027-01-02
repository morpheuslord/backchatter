# Changelog

Dates are in UTC. The app, the server and, from 1.0.1 on, the board's firmware share one version number.

## 1.0.1 (2027-01-02)

Fixes for the app and the server, and a much larger board firmware. Update the app and the server in any order.

### App: fixed

- When the phone changed networks while watching, for example from Wi-Fi to mobile data, other apps could lose their internet until you turned watching off and on again.
- With **Round places** on, exact places still went to your server with Bluetooth, tower and satellite scans. Now all are rounded to about 1 km. Places sent before the update stay exact on the server.
- The server refused NFC tag reads with unused or unreadable bytes. What the app understood of a tag now arrives too.
- Live forwarding sent the same records to your server again every few seconds.
- Live forwarding and whole packets used your domain, even when the phone reached the server at its home address. A device there that never answers no longer holds up sending.
- Whole packets could get lost without a message: after the first hour of watching, between two watch periods, and when you turned watching off during heavy traffic. The server now always learns how many were lost. Packets that 1.0.0 lost can't be brought back.
- Whole packets lacked the first packet of every connection, including the question of each DNS lookup.
- Whole packets went in short bursts, with pauses of up to a minute.
- Records waited on the phone after you turned watching off during a live recording.
- The app said **Up to date** while packets were still waiting.
- The notification of a recording could stay on **Watching connections**, without **Mark** and **Stop**.
- After a radio update of the board, the app could show **The board is restarting** for ever.

### App: changed

- **Send whole packets?** is asked until you answer, and Home shows a note until then. In 1.0.0, closing the question turned packets off without saying so. If you closed it or chose **Keep off** there, the app asks you once more. Nothing is sent before you agree.
- Waiting packets are also sent while watching is off, every 15 minutes.
- **Cell towers:** the map shows every tower the phone heard, now and in the last 3 months. One with a known place is a marker with a circle for how uncertain it is. One without is a dashed ring at its rough distance, because its direction isn't known. There is a list by distance, a searchable history, and both SIMs count. This hasn't been confirmed on a phone yet.
- The phone's key store now has to confirm your fingerprint or PIN before the app or the Lab opens. If the key store fails twice, Android's normal prompt is enough, so a fault can't lock you out. This hasn't been tried on a phone.

### Server

- Recordings and other files reach the server from anywhere, also through your domain. In 1.0.0 they waited for your home network. The phone encrypts them for the server first, so Cloudflare sees only their size and time. If you turned off **Accept recordings through the tunnel** under **Cleaning**, it stays off. The app then says that the server turns recordings away and names that switch. It asks again every 5 minutes.
- A backup from an older version, `1.0.0-dev1` included, can be restored into a newer server. A broken backup changes nothing, and the services start again either way.
- One missing or damaged file no longer stops a backup or a restore. It is skipped, and the backup page says how many files were skipped and names the first five.
- Pages work again within seconds after the database was away.
- Records from `1.0.0-dev1` with odd numbers or Wi-Fi ids no longer break pages or the update. Evidence stays as it came.
- The server's images hold far fewer parts with known security problems. The main image and the USB reader's are now built on Alpine instead of Debian, Caddy and age with updated parts, and PDF reports without ReportLab and Pillow. The new USB reader image hasn't been tried with a real reader.
- Deleting records also deletes the app and server names beside their packets, and their lines in AI analyses. Removing a phone with its records also deletes the findings about it. Evidence, findings in collections and the AI's written answers stay.

Updating from 1.0.0 needs only the new version number. From `1.0.0-dev1`, every browser signs in once more, and ports 3333 and 3443 are open on all addresses of the machine. `BIND` in `.env` narrows that to one address.

### Board firmware

For the Waveshare ESP32-P4-NANO. It now carries the same version number as the app and the server.

- **Every release has the firmware files.** You can [flash the board from your browser](https://morpheuslord.github.io/backchatter/board/flash/). The same page shows live what the board sends, as text, hex or binary, and takes commands.
- **New Wi-Fi tools:** a list of devices in range, a monitor for whole channels, and sending of test frames. The board refuses frames that disconnect others.
- **Wi-Fi captures** open in the app, and your own network's password decrypts them if the capture holds a device's sign-in. WPA3 stays closed.
- **Wi-Fi scans** mark networks with weak protection: open, WEP, old WPA, TKIP, WPS, or no protected management frames. When the air is busy, sign-in (EAPOL) packets are kept first.
- **The USB rules test** can now use the board's USB-A socket, with a [cable with its 5 V wire cut](https://morpheuslord.github.io/backchatter/board/wiring/#usb-test-cable). The header pins still work.
- **Bluetooth LE:** find devices, read what one offers, and send your own broadcast.
- **RFID with an RC522 reader:** find, read and write 13.56 MHz tags, and put a text or link on a card. The app picks the key that fits each sector, says which blocks it can't write and why, and writes the rest. **Write anyway** puts text or a link on a MIFARE Classic card that is in use or has its own keys. It can lock a sector for good, so it shows the changes first. [Wiring](https://morpheuslord.github.io/backchatter/board/wiring/)
- **Display with knob and buttons,** optional.
- **Radio spectrum** around 2.4 GHz, experimental and receive only. Recordings open in the app and can be shared as SigMF.

Each new tool has a page in the app under **Aux board**, and runs from a computer too. **Live serial** there shows every message between the phone and the board, decoded, as hex or binary, and takes commands. On one real board, the radio update, the Wi-Fi and Bluetooth scans, reading a MIFARE Classic card, writing text to it and recording raw samples work. Capture, monitor mode, sending, Zigbee, the live spectrum, the USB test and the browser flasher haven't been tried on one. Copying a whole card and **Write anyway** haven't been confirmed either. The display wasn't found there.

## 1.0.0 (2027-01-01)

The first release. [Status](https://morpheuslord.github.io/backchatter/status/) says how far each part has been tested, and [All methods](https://morpheuslord.github.io/backchatter/methods/) explains how each one works.

### App

For Android 12 or newer, on 64-bit ARM phones. It needs no root and no account.

- **Connections:** which app contacts which server, when, and how much it sends. Trackers and connections without encryption are marked.
- **Captures:** recordings with steps and markers, such as one app or a whole night, and a packet file for Wireshark if you want one.
- **App records:** servers, permissions, signer and changes of every app. They stay after you uninstall the app.
- **Blocking rules** for each app.
- **Decryption** of one app at a time, for 15 minutes, if that app accepts your certificate. You can hold, edit and resend requests, search for personal data, and export to Wireshark.
- **Forwarding to Burp,** or another proxy, for one app.
- **Certificates:** which apps can be read and why not, certificates, keys and pins found inside an app, and test copies and clones that accept your certificate.
- **System certificate,** only on rooted phones.
- **Key log import,** to open captured packets with keys from another tool. TLS 1.2 and 1.3, without QUIC.
- **Surroundings:** Wi-Fi, Bluetooth, cell towers and satellites live, with rough distances and places on a map, and warnings about tracking tags and unusual towers.
- **Tags:** reading, recording and writing NFC tags, and a library for them.
- **More tools:** home network scan, honeypot, link check, phone checkup, device proof, call forwarding, notifications and planted files.
- **Protection:** an encrypted database, a fingerprint lock and blocked screenshots.

### Server

Runs on your own machine with Docker, for Intel and ARM. Optional.

- Sign-in with passkeys, and the phone confirms each new browser.
- Works at your domain through a Cloudflare Tunnel, and at the machine's address at home.
- Live view, long history, search, maps, comparison, collections, and export as PDF, ZIP or SARIF.
- Whole packets in real time, field by field, and key log import. The app asks you before it sends the first packets.
- Translation of radio recordings, with your own decoders.
- AI analysis with Ollama, Claude, OpenAI or Gemini. Off unless you turn it on.
- Secrets are removed again on arrival. Nightly encrypted backups, and a restore script.

### Board firmware 0.1.0

For the Waveshare ESP32-P4-NANO. Optional. It isn't part of the download, so you [build it yourself](https://morpheuslord.github.io/backchatter/board/flash/).

- Wi-Fi survey and capture at 2.4 GHz, and the same for Zigbee and Thread. It only receives.
- A test that shows whether a computer blocks unknown USB devices.

### Not tested on real hardware

- **NFC and RFID:** never tried with real tags, cards or readers, on the phone or on the server.
- **The ESP32 board:** the firmware compiles and passes its tests in a simulator. It has never run on a board.
- **Rooted phones:** the system certificate has never been run on one. Use a spare phone.
- **USB-C:** never tried with real devices.
- **ARM servers:** the containers are built for ARM, but nobody has run them there.
- **AI analysis:** tested with simulated models only.

### Known problems

- The app could stop responding after longer use. A fix is in, but not confirmed on a phone. **Settings**, then **Why the app last closed**, saves the reason to a file.
- Most apps don't accept an added certificate. Some can be read as a test copy. Apps built with Flutter, apps with pins in their own native code and apps protected by Google Play stay closed.
- A clone's own data can't be browsed or saved.
- The phone can't write or send outside 13.56 MHz.
- Decryption reads HTTP/1.1 only. Contents of WebSockets aren't read.
