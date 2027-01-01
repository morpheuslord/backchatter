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

!!! warning "Not tried on a running server yet"

    Test a restore before you rely on this.

Run `scripts/backup-key.sh`. It makes a key pair, shows you the private half once, and puts the public half in `.env`. Then run `docker compose up -d`.

Every night at 03:00 the server writes the database and its own keys to one file, encrypted to your age key. Backups older than 30 days are deleted.

Keep the private half off the server. Without it, nobody can open a backup, including you.

Backups land in `server/backups`, on the same machine. Copy that folder elsewhere.

## Restore

This replaces the database, keys and files now on the server. `key.txt` holds the private half of the key.

```sh
scripts/restore.sh backups/backchatter-2027-01-01_0300.tar.age key.txt
```
