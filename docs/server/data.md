# Cleaning and backups

## Removed on arrival

The phone cleans first. The server checks again.

| Rule | Can be turned off |
|---|---|
| Passwords and session tokens | No |
| Hardware addresses of other people's devices | No |
| Email addresses and phone numbers become labels, such as `[email 3]` | Yes |
| Card numbers, except the last four digits | Yes |
| Places older than 30 days are rounded to about 100 m | Yes. Off at first |

Bluetooth sightings never leave the phone.

## How long it keeps things

| Data | Default |
|---|---|
| Connections, app records, towers, satellites, Wi-Fi, NFC, alerts | Always |
| Decrypted requests, capture sequences, timeline | 1 year |
| Radio recordings | 2 years |

You can change each period. Cleaning runs every night at 02:30. Records you put in a collection as evidence are never cleaned away.

## Backups

Set `BACKUP_RECIPIENT` to turn them on. Every night at 03:00 the server writes the database and its own keys to one file, encrypted to your age key. Backups older than 30 days are deleted.

Keep the private half of that age key off the server. Without it, nobody can open a backup, including you.

The backups sit on the same machine until you copy them elsewhere.
