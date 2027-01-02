# Status

Version 1.0.0, released on 1 January 2027. The [changelog](changelog.md) lists what it holds. [All methods](methods/index.md) has the same for every single check.

The app runs in emulators with Android 12 and 15, and test versions have been used on one phone.

!!! bug "Known problems"

    - The app could stop responding after longer use. A fix is in, and one phone ran without a freeze for the first 45 minutes. Longer use isn't confirmed yet. If it happens again, **Settings**, then **Why the app last closed**, saves the reason to a file.

    Version 1.0.0 also has the following problems. Version 1.0.1 is meant to fix them.

    - **Internet of other apps:** when the phone changes networks while **Watch connections** is on, for example from Wi-Fi to mobile data, other apps can lose their connection. Turn it off and on again.
    - **Exact places:** with **Round places** on, exact places still go to your server with Bluetooth, tower and satellite scans.
    - **NFC:** the server refuses many tag reads. The reads stay on the phone.
    - **Live forwarding** sends the same records again every few seconds, which uses more data than it should. It also uses your domain when the phone could reach the server at its home address. The records are still encrypted for your server. Turning off **Live forwarding** under **Your server** avoids both. Records then arrive in batches, a little later.
    - **Whole packets** can get lost without a message, for example after an hour of **Watch connections**. The first packet of every connection is always missing, DNS questions included. The rest goes only through your domain, in short bursts. Connection records aren't affected.
    - **Backups:** the server can't restore a backup made with `1.0.0-dev1`. The restore stops, and your current data isn't changed. With any backup, one damaged file in `backups/files` also stops the restore. The database and keys are back by then, but the files after it are missing. In both cases, `docker compose up -d` starts the server again.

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
| [Flashing from the browser](board/flash.md#from-the-browser) | <span class="is-wait">Tested with a simulated board only</span> |
| New tools of firmware 1.0.1 | <span class="is-wait">Tested in the simulator.</span> The app's pages for them passed their tests with a simulated board |
| Radio, RC522 reader, display, USB test, radio update | <span class="is-no">Never tried on hardware</span> |
