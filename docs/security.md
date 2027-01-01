# Security

Backchatter sees every connection on your phone, which makes it worth attacking. These are the rules it is built around.

## On the phone

- The database is encrypted with a key held in the phone's secure hardware, and excluded from backups.
- Unencrypted traffic from the app itself is switched off.
- The app locks with your fingerprint or PIN, and blocks screenshots.
- The key of the decryption certificate can't leave the secure hardware. Reading ends after 15 minutes or when the screen locks.
- No other app can start its recording service or give it orders.
- Its own traffic is kept out of the VPN slot.

## Between phone and server

- Every batch is encrypted to your server's key and signed by the phone, inside the normal HTTPS connection.
- When you pair, phone and server work out the same six digits separately. If they differ, someone is in between.
- The server can't send commands to the phone.

## On the server

- Passkeys only. The first setup needs a code from the server's log. Setup and recovery codes can be [limited to your own network](server/install.md#your-domain-at-home).
- On your own network, browsers use port 3443 with encryption and a certificate the server made itself. Port 3333 is for the tunnel and the phone, whose data is encrypted before it is sent. [Who can read what](server/install.md#who-can-read-what) compares the ways in.
- Radio recordings come from strangers, so a separate short-lived process reads them, without access to secrets.
- Server code can reach only a [short list of addresses](server/install.md#what-it-contacts).

## What GitHub checks

Every push runs the [Security workflow](https://github.com/morpheuslord/backchatter/actions/workflows/security.yml): code scans for every language here, a search for passwords and keys in the whole history, and known vulnerabilities in the packages. On Mondays it also covers the finished server containers.

When the app changes, the [Device workflow](https://github.com/morpheuslord/backchatter/actions/workflows/device.yml) also runs it in emulators with Android 12 and 15. From the outside, it checks that the record is encrypted, the lock holds, no port is open and other apps can't reach closed parts.

CodeQL can't read Dart, so the app's screens are checked with Semgrep rules written for this project. Those match patterns and can miss a problem that spans several files. [SECURITY.md](https://github.com/morpheuslord/backchatter/blob/main/SECURITY.md) lists each check and what none of them covers.

To run the same scans on your computer, see [Build from source](develop.md#security-scans).

## Report a problem

Please don't describe a vulnerability in a public issue. If the repository's [Security tab](https://github.com/morpheuslord/backchatter/security) offers **Report a vulnerability**, use that. Otherwise open an issue that asks for a private contact, without details.
