# Status

Version 1.0.1, of 2 January 2027. The [changelog](changelog.md) lists what it holds. [All methods](methods/index.md) has the same for every single check.

The app runs in emulators with Android 12 and 15, and test versions have been used on one phone.

!!! bug "Known problems"

    - The app could stop responding after longer use. A fix is in, and one phone ran without a freeze for the first 45 minutes. Longer use isn't confirmed yet. If it happens again, **Settings**, then **Why the app last closed**, saves the reason to a file.
    - Google Play Protect may block the install, for 1.0.0 too. [What the warning means and how to install](app/index.md#play-protect-blocks-the-install).
    - Update from 1.0.0. It can cut other apps off the internet when the phone changes networks, sends some exact places despite **Round places**, and loses whole packets. The [changelog](changelog.md) lists everything 1.0.1 fixes.

## App

| Feature | State |
|---|---|
| Connections, captures, app records, trackers, blocking rules | <span class="is-wait">Written, being tested</span> |
| Decryption | <span class="is-ok">Works on a phone</span> with an app that accepts the certificate |
| Holding and resending | <span class="is-wait">Written, being tested</span> |
| Readable apps | <span class="is-ok">Works on a phone</span> |
| Certificates of other apps, deep search, test copies | <span class="is-wait">Written, being tested.</span> Many apps stay closed even as a copy |
| Clones beside the original | <span class="is-wait">Written, being tested.</span> Their data can't be browsed or saved yet |
| Forwarding to Burp, rebuilt packet file | <span class="is-wait">Written.</span> Code tests only |
| System certificate on rooted phones | <span class="is-no">Never run on a rooted phone</span> |
| Wi-Fi, Bluetooth, towers, satellites, maps | <span class="is-wait">Written, being tested</span> |
| Map and history of cell towers, new in 1.0.1 | <span class="is-wait">Written.</span> Not confirmed on a phone yet |
| The other tools, findings, sweeps | <span class="is-wait">Written, being tested</span> |
| Fingerprint lock | <span class="is-wait">Written, being tested.</span> The check by the key store, new in 1.0.1, hasn't been tried on a phone |
| Sending to your server | <span class="is-ok">Works with a phone,</span> on a pre-release. Whole packets were tested with a simulated phone only |
| NFC and RFID | <span class="is-no">Not tried with real tags or readers</span> |
| USB-C | <span class="is-no">Not tried with real devices</span> |
| Writing or sending outside 13.56 MHz | <span class="is-no">Not built</span> |
| Getting TLS keys out of an app | <span class="is-no">Planned</span> |
| [Live serial](board/index.md#live-serial) view of the board | <span class="is-wait">Tested with a simulated board only</span> |
| Link to the add-on board | <span class="is-ok">Works with a real board</span> |

## Server

| Feature | State |
|---|---|
| Receiving, cleaning, search, sign-in, web interface | <span class="is-ok">Tested in running containers</span> with made-up data |
| Backup and restore | <span class="is-ok">Tested in running containers</span> |
| Whole packets, key log import, Bluetooth, places | <span class="is-ok">Tested in running containers</span> with a simulated phone |
| Sign-in at home, with the phone | <span class="is-ok">Tested in running containers</span> with a simulated phone |
| Cloudflare Tunnel, and the extra lock with Cloudflare Access | <span class="is-ok">Tested in running containers.</span> The tunnel itself works, Cloudflare Access hasn't been tried |
| AI analysis | <span class="is-wait">Written.</span> Not tried with a real Ollama or a cloud key |
| Street maps and satellite orbits | <span class="is-ok">Tested in running containers,</span> downloads included |
| USB NFC reader | <span class="is-wait">Tested with a simulated tag only</span> |
| ARM machines | <span class="is-no">Not tried</span> |

## Board

| Feature | State |
|---|---|
| Message format, commands, locks, frame parsers | <span class="is-ok">Tested in the simulator</span> |
| Firmware | <span class="is-ok">Runs on one real board,</span> with chip version 3.2. The file for versions before 3.0 hasn't been tried |
| [Flashing](board/flash.md#from-the-browser) and [live view](board/flash.md#live-view) in the browser | <span class="is-wait">Tested with a simulated board only</span> |
| Reading a card with the RC522, and writing text to it | <span class="is-ok">Work on a real board,</span> with one MIFARE Classic 1K |
| Radio update | <span class="is-ok">Worked on one real board</span> |
| Recording raw samples | <span class="is-wait">Runs on a real board.</span> Nobody has checked the samples yet |
| Wi-Fi and Bluetooth scans | <span class="is-ok">Work on a real board</span> |
| Wi-Fi capture, monitor mode and sending, reading a Bluetooth device, Bluetooth broadcast, Zigbee, live spectrum, USB test | <span class="is-no">Not tried on a real board</span> |
| Copying a whole card, and **Write anyway** | <span class="is-wait">Not confirmed on a real card yet</span> |
| Decrypting a Wi-Fi capture, opening recordings | <span class="is-wait">Written, tested with made-up data only</span> |
| Display with knob | <span class="is-no">Not found on the one board it was connected to</span> |
