# Your own server

The phone forgets connections after 7 days. The server keeps the long history, draws it on maps, and lets you search and compare. You run it, on a machine at home.

<div class="shots screen">
<figure><img class="in-light" src="../assets/shots/server/towers-light.webp" alt="Map with cell towers along a route, one of them marked with an alert" width="1600" height="1000" loading="lazy"><img class="in-dark" src="../assets/shots/server/towers-dark.webp" alt="Map with cell towers along a route, one of them marked with an alert" width="1600" height="1000" loading="lazy"><figcaption>Towers, with made-up data. The red one dropped the phone to 2G</figcaption></figure>
</div>

!!! note "Not tried with a real phone yet"

    Server and app are both written and tested, but a real phone and a real server haven't been paired so far.

## What it does

| Section | What you find there |
|---|---|
| Live, Traffic, Apps, Timeline | What the phone sent, as it arrives or years back |
| Traffic, **Packets** of a connection | [Whole packets](../methods/server.md#whole-packets), field by field, and a download for Wireshark |
| Towers, Wi-Fi, Bluetooth, Satellites | Sightings on a map, and where each satellite was at that moment |
| Radio | Recordings translated into readable messages. You can edit a copy and write your own decoders |
| NFC | Tags you read, and tags you design for the phone to write |
| Findings, Collections | Evidence you keep, with notes. Export as PDF, ZIP or SARIF |
| History | Two devices or two app versions side by side |
| [AI analysis](ai.md) | A model of your choice searches a fixed set of records |

<div class="shots screen">
<figure><img class="in-light" src="../assets/shots/server/radio-light.webp" alt="A recorded Wi-Fi frame, byte by byte, with the meaning of each field" width="1600" height="1000" loading="lazy"><img class="in-dark" src="../assets/shots/server/radio-dark.webp" alt="A recorded Wi-Fi frame, byte by byte, with the meaning of each field" width="1600" height="1000" loading="lazy"><figcaption>Radio translates a recording field by field. This one is made up</figcaption></figure>
</div>

The server can't transmit radio signals, and it can't send commands to the phone.

## Pair your phone

1. [Install the server](install.md) and sign in.
2. At your domain, open **Devices** and add a phone. It shows a code that works for 5 minutes.
3. In the app, open **Settings**, then **Your server**, and scan the code.
4. Compare the numbers on both screens. If they differ, tap **They're different**: someone is in between.

Then choose what the phone sends. Contents of decrypted requests and packet files are off at first. If you turn contents on, those from banking, payment, password and health apps are sent too. You can limit sending to Wi-Fi or to charging.

!!! warning "Whole packets go along, without a switch"

    While **Watch connections** is on, the phone sends every packet of its traffic to a server from `1.0.0-dev2` on. Nothing is removed, so a password in a connection without encryption is readable on the server. There is no separate switch for this yet. **Only on Wi-Fi** is on at first and keeps it off mobile data, where it would about double your usage.

## How data gets there

1. The phone encrypts each batch to your server's key and signs it with a key from its secure hardware.
2. The server checks the signature, cleans the records a second time, and stores them.
3. It answers for every record: stored, already there, or refused with a reason.

At home the phone sends straight to the server's address. Elsewhere it uses your domain, and Cloudflare Tunnel carries the data. Cloudflare ends the outer encryption at its edge, so the inner one keeps the records private on their way in. The pages you open in the browser don't have that second layer. See [Who can read what](install.md#who-can-read-what).

Live forwarding sends a copy. Your phone's own traffic doesn't pass through the server.

Developers can read the [message format](../reference/phone-server.md).
