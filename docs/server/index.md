# Your own server

The phone forgets connections after 7 days. The server keeps the long history, draws it on maps, and lets you search and compare. You run it, on a machine at home.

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

The server can't transmit radio signals, and it can't send commands to the phone.

## How data gets there

1. The phone encrypts each batch to your server's key and signs it with a key from its secure hardware.
2. The server checks the signature, cleans the records a second time, and stores them.
3. It answers for every record: stored, already there, or refused with a reason.

Cloudflare Tunnel can carry this when you are away. Cloudflare ends the outer encryption at its edge, so the inner one is what keeps the contents private.

Live forwarding sends a copy. Your phone's own traffic doesn't pass through the server.

Developers can read the [message format](../reference/phone-server.md).
