# Cleaning and backups

## Removed on arrival

The phone cleans first. The server checks again.

| Rule | Can be turned off |
|---|---|
| Passwords, PINs, one-time codes, tokens and account numbers it recognises | No |
| Hardware addresses of other people's devices | No |
| Email addresses and phone numbers become labels, such as `[email 3]` | Yes |
| Card numbers, except the last four digits | Yes |
| Places older than 30 days are rounded to about 100 m | Yes. Off at first |

<div class="shots screen">
<figure><img class="in-light" src="../../assets/shots/server/cleaning-light.webp" alt="Cleaning page with its switches and a text before and after cleaning" width="1600" height="1000" loading="lazy"><img class="in-dark" src="../../assets/shots/server/cleaning-dark.webp" alt="Cleaning page with its switches and a text before and after cleaning" width="1600" height="1000" loading="lazy"><figcaption>Under Cleaning you can paste a text and see what would be removed</figcaption></figure>
</div>

A secret under an unusual name can be missed. Look through the records before you share them.

Two kinds of data are stored without this cleaning, for a short time:

- **Bluetooth** records, because their bytes would be mistaken for secrets. They are deleted after 1 day.
- **Whole packets**, exactly as they crossed the phone. A password in a connection without encryption is in there.


## How long it keeps things

| Data | Default |
|---|---|
| Connections, app records, towers, satellites, Wi-Fi, NFC, alerts | Always |
| Decrypted requests, capture sequences, timeline | 1 year |
| Radio recordings | 2 years |
| Whole packets, and the keys that open them | 7 days, 20 GB at most. The oldest go first |
| Bluetooth | 1 day. Can't be changed |

You can change the other periods. Cleaning runs every night at 02:30. Records you put in a collection as evidence are never cleaned away.

Bluetooth is mostly other people's phones, watches and earbuds. That is why those records are in no backup, search, export, collection or AI analysis either.

## Deleting records

Deleting records also deletes the app and server names beside their packets, and their lines in AI analyses. Removing a phone with its records also deletes the findings about it. Evidence, findings in collections and the AI's written answers stay.

## Backups

Run `scripts/backup-key.sh`. It makes a key pair, shows you the private half once, and puts the public half in `.env`. Then run `docker compose up -d`.

Every night at 03:00 the server writes the database and its own keys to one file, encrypted to your age key. Radio recordings and other files go into `backups/files`, each encrypted once. Backups older than 30 days are deleted. Whole packets and Bluetooth aren't in them. A missing or damaged file is skipped, and the backup page says how many were skipped and names the first five.

Keep the private half off the server. Without it, nobody can open a backup, including you.

Backups land in the `backups` folder next to `compose.yaml`, or in your `DATA_DIR`, on the same machine. Copy that folder elsewhere.

## Restore

This was tested on running containers: back up, delete everything, restore. Still, try it once with your own key before you need it.

A restore replaces the database, keys and files now on the server. Backups from older versions work too. A broken backup changes nothing, and damaged files are skipped and listed. `key.txt` holds the private half of the key.

```sh
scripts/restore.sh backups/backchatter-2027-01-01_0300.tar.age key.txt
```
