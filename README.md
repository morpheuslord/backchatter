<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/banner-dark.svg">
  <img src="docs/assets/banner-light.svg" alt="Backchatter. A day of background contacts for four example apps: Idle Quest, last opened 10 days ago, made 96. Flashlight made 4, Browser 58, Photo Backup 20." width="100%">
</picture>

Nobody opened Idle Quest for ten days, yet it contacted its servers 96 times yesterday. It's an invented app, showing what Backchatter finds on a real phone.

Backchatter is an Android app that records which servers every app on your phone contacts, when, and how much it sends. No root, no ADB, no account.

[![App](https://github.com/morpheuslord/backchatter/actions/workflows/app.yml/badge.svg?branch=main)](https://github.com/morpheuslord/backchatter/actions/workflows/app.yml)
[![Server](https://github.com/morpheuslord/backchatter/actions/workflows/server.yml/badge.svg?branch=main)](https://github.com/morpheuslord/backchatter/actions/workflows/server.yml)
[![Firmware](https://github.com/morpheuslord/backchatter/actions/workflows/firmware.yml/badge.svg?branch=main)](https://github.com/morpheuslord/backchatter/actions/workflows/firmware.yml)
[![Security](https://github.com/morpheuslord/backchatter/actions/workflows/security.yml/badge.svg?branch=main)](https://github.com/morpheuslord/backchatter/actions/workflows/security.yml)
[![Docs](https://github.com/morpheuslord/backchatter/actions/workflows/docs.yml/badge.svg?branch=main)](https://github.com/morpheuslord/backchatter/actions/workflows/docs.yml)

**[Docs](https://morpheuslord.github.io/backchatter/)** &nbsp; **[Set up everything](docs/setup.md)** &nbsp; **[Install the app](docs/app/index.md)** &nbsp; **[Test an app](docs/methodology/index.md)** &nbsp; **[All methods](docs/methods/index.md)** &nbsp; **[Server](docs/server/index.md)** &nbsp; **[Board](docs/board/index.md)** &nbsp; **[What works today](docs/status.md)**

> [!NOTE]
> The current version is [1.0.1](https://github.com/morpheuslord/backchatter/releases). NFC and the option for rooted phones have never been tried on real hardware, and the ESP32 board only in part. [Status](docs/status.md) lists how far each part is tested, and the [changelog](CHANGELOG.md) what it holds. The four phone pictures show the design with sample data.

<table><tr>
<td width="25%" valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/assets/shots/app/today-dark.webp"><img src="docs/assets/shots/app/today-light.webp" alt="Home screen with live network activity and the busiest apps"></picture><br><b>Who is talking</b><br>Live traffic and the busiest apps</td>
<td width="25%" valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/assets/shots/app/report-dark.webp"><img src="docs/assets/shots/app/report-light.webp" alt="An app's record with findings and a 24-hour chart"></picture><br><b>One record per app</b><br>Servers, permissions, signer. It stays after you uninstall</td>
<td width="25%" valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/assets/shots/app/intercept-dark.webp"><img src="docs/assets/shots/app/intercept-light.webp" alt="List of decrypted requests"></picture><br><b>Inside the requests</b><br>For browsers and your own apps</td>
<td width="25%" valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/assets/shots/app/cell-dark.webp"><img src="docs/assets/shots/app/cell-light.webp" alt="Map of cell towers with signal over time"></picture><br><b>Around you</b><br>Towers, satellites, Wi-Fi and more</td>
</tr></table>

## Leave it running overnight

1. Tap **Record** and pick **Overnight**.
2. Lock the phone and go to sleep.
3. In the morning, see who was awake: which apps, which servers, which of them are trackers, and what went out without encryption.

It records through Android's VPN slot, on the phone itself. Your traffic still goes where it always went. If Android interrupts the recording, you see a gap and its reason.

## Three parts

| | What it does | Needs |
|---|---|---|
| **App** | Records connections and captures, keeps app records, blocks what you choose, and runs [checks](docs/app/tools.md) on your phone and what is around it | Android 12 or newer |
| **[Server](docs/server/index.md)** | Keeps the long history, draws maps, decodes radio recordings, lets a model of your choice look for problems | A machine at home |
| **[Add-on board](docs/board/index.md)** | Captures 2.4 GHz Wi-Fi, Bluetooth LE and Zigbee, sends Wi-Fi test frames, reads RFID tags, tests whether a computer blocks unknown USB devices | An ESP32-P4-NANO |

You only need the app. It works without the other two. [Set up everything](docs/setup.md) lists the parts, accounts and steps for all three.

<picture><source media="(prefers-color-scheme: dark)" srcset="docs/assets/shots/server/radio-dark.webp"><img src="docs/assets/shots/server/radio-light.webp" alt="The server's radio page: a recorded Wi-Fi frame, byte by byte, with the meaning of each field" width="100%"></picture>

The server translates a radio recording field by field. This one is made up.

## Where your data goes

- On the phone, everything is in a database encrypted with a key from the phone's secure hardware. Connections clear after 7 days.
- Your records stay on the phone unless you set up your own server. What the phone sends there is encrypted to that server's key, so a tunnel provider can't read it on the way. It can see [the pages you open](docs/server/install.md#who-can-read-what). [A few tools](docs/app/data.md#what-leaves-the-phone), such as the street map, contact other sites when you use them.
- Decrypted traffic can hold passwords, codes and payment details, from banking apps too. It stays encrypted on the phone, for 7 days.

[Security](docs/security.md) explains the rules in full, and [Limits](docs/reference/limits.md) what Android doesn't allow and what Backchatter refuses to do.

## Build it

```sh
git clone https://github.com/morpheuslord/backchatter
cd backchatter
flutter pub get
flutter run
```

You need the Flutter version named in `.flutter-version`, JDK 17 or newer and the Android SDK. [Build from source](docs/develop.md) covers the server, the firmware, the tests and the security scans.

The docs are online at [morpheuslord.github.io/backchatter](https://morpheuslord.github.io/backchatter/). To see your own changes to them first:

```sh
pip install --require-hashes -r docs/requirements.txt
mkdocs serve
```

---

Record only devices and networks that are yours, or that you have permission to test. Testing a company's servers needs its permission or a disclosure policy that covers it.

## Licence

Backchatter is free software under the [GNU General Public License, version 3](LICENSE). You may use, change and share it. Whoever passes it on, changed or not, has to pass on the source under the same licence. It comes without any warranty.

The board's firmware has one [extra permission](firmware/LICENSE-EXCEPTION.md), for Espressif's compiled radio libraries. Fonts, icons and libraries from others keep [their own licences](THIRD_PARTY.md).
