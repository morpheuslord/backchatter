# Security

Backchatter sees every connection on your phone, which makes it worth attacking. These are the rules it is built around.

## On the phone

- The database is encrypted with a key held in the phone's secure hardware, and excluded from backups.
- Unencrypted traffic from the app itself is switched off.
- No other app can start its recording service or give it orders.
- Its own traffic is kept out of the VPN slot.

## Between phone and server

- Every batch is encrypted to your server's key and signed by the phone, inside the normal HTTPS connection.
- When you pair, phone and server work out the same six digits separately. If they differ, someone is in between.
- The server can't send commands to the phone.

## On the server

- Passkeys only. Recovery codes work on the home network only.
- Radio recordings come from strangers, so a separate short-lived process reads them, without access to secrets.
- Server code can reach only a [short list of addresses](server/install.md#what-it-contacts).

## Report a problem

Please don't describe a vulnerability in a public issue. If the repository's [Security tab](https://github.com/morpheuslord/backchatter/security) offers **Report a vulnerability**, use that. Otherwise open an issue that asks for a private contact, without details.
