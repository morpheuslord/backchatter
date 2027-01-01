# Data on the phone

Everything sits in one encrypted database. Its password is random and locked with a key in the phone's secure hardware, so a copied file is useless on another device. Android's backups skip it.

| Data | Kept for |
|---|---|
| App records | Until you delete them |
| Connections, decrypted requests and rule changes | 7 days |
| Captures, with their markers and steps | 7 days |
| Networks, towers and devices the tools have seen, with places | 90 days. Bluetooth devices 1 day |
| Tool results, tag readings and honeypot visits | 90 days |
| Pieces of the street map | 30 days |

**Storage** in Settings has two buttons. One deletes connections, decrypted requests and captures. The other deletes tool results. App records and saved tags stay.

## What leaves the phone

Without a [server](../server/index.md), your records stay on the phone. With one, you choose what goes there, [whole packets](../server/index.md#whole-packets) included. These features contact the internet, and only when you use them:

| Feature | Who sees what |
|---|---|
| Street map, off at first | OpenStreetMap sees your internet address and roughly the area |
| Tower positions, off at first | BeaconDB sees which towers you look up |
| Links and QR | The sites behind the link see your internet address |
| Get a server's certificate | That server sees one connection |
| Resend a request | The server gets your request |

## Fingerprint lock

If your phone has a screen lock, Backchatter asks for your fingerprint or PIN after the screen was off, or after 5 minutes in another app. Screenshots of the app are blocked too. Both have a switch in **Settings**.

## Uninstalling

If you uninstall Backchatter, Android deletes the database and the key. There is no way to get the data back, unless you sent it to [your own server](../server/index.md).
