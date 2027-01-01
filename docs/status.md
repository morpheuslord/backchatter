# Status

What is on the `main` branch, as of 1 January 2027. Version 1.0.0 isn't released yet. App tests run on an Android 14 emulator, not on a phone so far.

## App

| Feature | State |
|---|---|
| Watch connections, with app, server, size and time | <span class="is-wait">Written, being tested</span> |
| Captures in the background, steered from the notification | <span class="is-wait">Written, being tested</span> |
| App records: servers, permissions, signer and version history | <span class="is-wait">Written, being tested</span> |
| Tracker names and unencrypted connections | <span class="is-wait">Written, being tested</span> |
| Phone checkup, 11 settings | <span class="is-wait">Written, being tested</span> |
| Decryption | <span class="is-wait">Engine and tests only, no screens</span> |
| Towers, satellites, Wi-Fi, Bluetooth and the other tools | <span class="is-no">Not yet</span> |
| Sending to a server | <span class="is-no">Not yet</span> |
| NFC | <span class="is-no">Not yet.</span> Will ship untested on a real phone |
| Link to the add-on board | <span class="is-no">Not yet.</span> Will ship untested on a real board |

## Server

| Feature | State |
|---|---|
| Receiving, cleaning, search, sign-in, AI analysis, backups | <span class="is-wait">Written.</span> Tested against real Postgres and Redis |
| Web interface | <span class="is-wait">Written, being tested</span> |
| Containers with Docker Compose | <span class="is-wait">Start and run, being tested</span> |
| Backup and restore, Cloudflare Tunnel | <span class="is-wait">Written, not tried on a running server</span> |
| USB NFC reader | <span class="is-wait">Tested with a simulated tag only</span> |
| A real phone paired with it | <span class="is-no">Not tried</span> |

## Board

| Feature | State |
|---|---|
| Message format, commands, locks, frame parsers | <span class="is-ok">Tested in the simulator</span> |
| Firmware for both chips | <span class="is-wait">Compiles, never run</span> |
| Radio reception, USB test, radio update | <span class="is-no">Never tried on hardware</span> |
