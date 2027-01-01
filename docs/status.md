# Status

Version 1.0.0, released on 1 January 2027. The [changelog](changelog.md) lists what it holds. [All methods](methods/index.md) has the same for every single check.

The app runs in emulators with Android 12 and 15, and test versions have been used on one phone.

!!! bug "Known problems"

    - The app could stop responding after longer use. A fix is in, but not confirmed on a phone yet. If it happens again, **Settings**, then **Why the app last closed**, saves the reason to a file.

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
| The other tools, findings, sweeps | <span class="is-wait">Written, being tested</span> |
| Fingerprint lock | <span class="is-wait">Written, being tested</span> |
| Sending to your server | <span class="is-ok">Works with a phone,</span> on a pre-release. Whole packets were tested with a simulated phone only |
| NFC and RFID | <span class="is-no">Not tried with real tags or readers</span> |
| USB-C | <span class="is-no">Not tried with real devices</span> |
| Writing or sending outside 13.56 MHz | <span class="is-no">Not built</span> |
| Getting TLS keys out of an app | <span class="is-no">Planned</span> |
| Link to the add-on board | <span class="is-wait">Works with a simulated board.</span> Never tried on a real one |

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
| Firmware for both chips | <span class="is-wait">Compiles, never run</span> |
| Radio reception, USB test, radio update | <span class="is-no">Never tried on hardware</span> |
