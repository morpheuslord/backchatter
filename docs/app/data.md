# Data on the phone

Everything sits in one encrypted database. Its password is random and locked with a key in the phone's secure hardware, so a copied file is useless on another device. Android's backups skip it.

| Data | Kept for |
|---|---|
| App records | Until you delete them |
| Connections, decrypted requests and rule changes | 7 days |
| Captures, with their markers and steps | 7 days |
| Networks, towers and devices the tools have seen, with places | 90 days. Bluetooth devices 1 day |
| Tool results and honeypot visits | 90 days |

**Settings** has a button that deletes all connections, decrypted requests and captures at once. App records and tool results stay.

## Fingerprint lock

If your phone has a screen lock, Backchatter asks for your fingerprint or PIN after the screen was off, or after 5 minutes in another app. It also blocks screenshots of its own screens. Turn this off in **Settings** if you don't want it.

## Uninstalling

If you uninstall Backchatter, Android deletes the database and the key. There is no way to get the data back, unless you sent it to [your own server](../server/index.md).
