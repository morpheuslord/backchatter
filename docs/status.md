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
| Decryption, holding, resending | <span class="is-wait">Written, being tested</span> |
| Blocking rules per app | <span class="is-wait">Written, being tested</span> |
| Fingerprint lock | <span class="is-wait">Written, being tested</span> |
| Wi-Fi, Bluetooth, towers, satellites, sound beacons, magnets | <span class="is-wait">Written, being tested.</span> Detail pages are still missing |
| Home network, honeypot, device proof, calls and SIM | <span class="is-wait">Written, being tested.</span> Detail pages are still missing |
| Links, console, notifications, planted files, package, quarantine | <span class="is-no">Tiles only, not usable yet</span> |
| Sending to a server | <span class="is-no">Empty page</span> |
| NFC | <span class="is-no">Empty page.</span> Will ship untested on a real phone |
| USB-C and Shell | <span class="is-no">Empty pages</span> |
| Link to the add-on board | <span class="is-no">Empty page.</span> Will ship untested on a real board |

## Server

| Feature | State |
|---|---|
| Receiving, cleaning, search, sign-in, web interface | <span class="is-ok">Tested in running containers</span> with made-up data |
| Backup and restore | <span class="is-ok">Tested in running containers</span> |
| Access check for the tunnel | <span class="is-ok">Tested.</span> A real Cloudflare Tunnel hasn't been tried |
| AI analysis | <span class="is-wait">Written.</span> Not tried with a real Ollama or a cloud key |
| Street maps and satellite orbits | <span class="is-wait">Written.</span> Their downloads haven't been tried |
| USB NFC reader | <span class="is-wait">Tested with a simulated tag only</span> |
| A real phone paired with it, ARM machines | <span class="is-no">Not tried</span> |

## Board

| Feature | State |
|---|---|
| Message format, commands, locks, frame parsers | <span class="is-ok">Tested in the simulator</span> |
| Firmware for both chips | <span class="is-wait">Compiles, never run</span> |
| Radio reception, USB test, radio update | <span class="is-no">Never tried on hardware</span> |
