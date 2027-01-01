# Your own server

The phone forgets connections after 7 days. The server keeps the long history, draws it on maps, and lets you search and compare. You run it, on a machine at home.

<div class="shots screen">
<figure><img class="in-light" src="../assets/shots/server/towers-light.webp" alt="Map with cell towers along a route, one of them marked with an alert" width="1600" height="1000" loading="lazy"><img class="in-dark" src="../assets/shots/server/towers-dark.webp" alt="Map with cell towers along a route, one of them marked with an alert" width="1600" height="1000" loading="lazy"><figcaption>Towers, with made-up data. The red one dropped the phone to 2G</figcaption></figure>
</div>

!!! warning "The app can't send to it yet"

    You can [install the server](install.md) and sign in, but no phone has been paired with it so far.

## What it does

| Section | What you find there |
|---|---|
| Live, Traffic, Apps, Timeline | What the phone sent, as it arrives or years back |
| Towers, Wi-Fi, Satellites | Sightings on a map, and where each satellite was at that moment |
| Radio | Recordings translated into readable messages. You can edit a copy and write your own decoders |
| NFC | Tags you read, and tags you design for the phone to write |
| Findings, Collections | Evidence you keep, with notes. Export as PDF, ZIP or SARIF |
| History | Two devices or two app versions side by side |
| [AI analysis](ai.md) | A model of your choice searches a fixed set of records |

<div class="shots screen">
<figure><img class="in-light" src="../assets/shots/server/radio-light.webp" alt="A recorded Wi-Fi frame, byte by byte, with the meaning of each field" width="1600" height="1000" loading="lazy"><img class="in-dark" src="../assets/shots/server/radio-dark.webp" alt="A recorded Wi-Fi frame, byte by byte, with the meaning of each field" width="1600" height="1000" loading="lazy"><figcaption>Radio translates a recording field by field. This one is made up</figcaption></figure>
</div>

The server can't transmit radio signals, and it can't send commands to the phone.

## How data gets there

1. The phone encrypts each batch to your server's key and signs it with a key from its secure hardware.
2. The server checks the signature, cleans the records a second time, and stores them.
3. It answers for every record: stored, already there, or refused with a reason.

Cloudflare Tunnel can carry this when you are away. Cloudflare ends the outer encryption at its edge, so the inner one is what keeps the contents private.

Live forwarding sends a copy. Your phone's own traffic doesn't pass through the server.

Developers can read the [message format](../reference/phone-server.md).
