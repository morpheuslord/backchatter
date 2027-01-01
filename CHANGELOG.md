# Changelog

Dates are in UTC. The app and the server share one version number. The board's firmware counts separately.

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
