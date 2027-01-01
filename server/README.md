# Backchatter server

Keeps what the phone sends: the long history, maps, radio recordings, NFC tags and AI analysis. It runs on your own machine with Docker.

## Start it

You need Docker with Compose, and a domain at Cloudflare.

```sh
cp .env.example .env             # set DOMAIN
docker compose up -d
docker compose logs api | grep "Setup code"
```

The server now answers at `http://<this machine's address>:3333`, for example `http://192.168.1.5:3333`. In your Cloudflare tunnel, add a public hostname: your domain, with that address as the service. Use the address, not a container's name, and `http`, not `https`.

If you don't run cloudflared yet, put a tunnel's token in `TUNNEL_TOKEN` and the server runs its own. Don't reuse the token of a tunnel that runs elsewhere: Cloudflare would spread all its sites over both machines.

Open `https://<DOMAIN>`, enter the setup code and create your passkey. Then pair the phone under Devices.

With Komodo, name the stack `backchatter` and give it `compose.yaml` and the same variables. Add `prepare` to the services its status check ignores: it runs once and ends.

## At home and from outside

Both work at the same time, with the same data.

| | `https://<DOMAIN>` | `http://192.168.x.x:3333` |
|---|---|---|
| Sign in with | A passkey, then the phone for a new browser | The paired phone, or a recovery code |
| First setup, new passkeys, new phones, keys and recovery codes | Yes | No |
| Decrypted contents | Yes, unless `CONTENTS_THROUGH_TUNNEL=false` | No |
| Everything else | Yes | Yes |

Browsers allow passkeys only at a name with https, never at a bare address. That's why the phone signs you in at home.

## Who can read what

**Through the tunnel**, Cloudflare ends the encryption at its edge. It can read everything your browser shows and sends: app names, servers, places, all of it, and decrypted contents when you open them.

**On your network**, the plain address is not encrypted at all. Someone who can listen to your network can read the pages you open and use your session while they pose as your device. A copied session doesn't work at the domain, and it can't add a passkey or a phone. Other web services on the same machine get the session cookie too, because browsers don't tell ports apart. Use the domain on a network you don't trust.

**What the phone sends** is encrypted to your server and signed, on both ways. Neither Cloudflare nor your network can read it.

Don't forward port 3333 from your router to the internet. `BIND=192.168.1.5` opens it on one address of the machine only.

## Extras

Set them in `COMPOSE_PROFILES`, separated by commas, then run `docker compose up -d`.

| Extra | What it adds |
|---|---|
| `ai` | Analysis with Ollama (`OLLAMA_URL`), or with Claude, OpenAI or Gemini keys, which you add on the page |
| `lab` | The domain on your own network too, with a certificate, on ports 80 and 443. Passkeys and decrypted contents then work at home without Cloudflare |
| `nfc` | A USB NFC reader on this machine |

**lab** makes its own certificate, which every browser and phone must be told to trust. Fetch it with `docker compose cp lab:/data/caddy/pki/authorities/local/root.crt .` With `CERTIFICATE=cloudflare` and an API token for the zone in `CF_API_TOKEN` it gets a public one. Your router or DNS has to point the domain to this machine.

**nfc**: if the machine's own driver holds the reader, put `blacklist pn533_usb` and `blacklist pn533` in `/etc/modprobe.d/nfc.conf` and restart.

**Cloudflare Access** is an extra lock. Set `CF_ACCESS_TEAM` and `CF_ACCESS_AUD`, and every page request must be signed by it. Add a second Access application for the path `/ingest` with a bypass policy, or the phone can't get in.

| Also | How |
|---|---|
| Streets on the maps | `scripts/get-map.sh 76.8,12.7,78.0,13.3` (west, south, east, north) |
| Nightly encrypted backups | `scripts/backup-key.sh`, then `docker compose up -d` |
| Restore | `scripts/restore.sh backups/<file>.tar.age key.txt` |

## Updating

Set `VERSION` in `.env` to the release, then:

```sh
docker compose pull && docker compose up -d
```

More in [docs/server](https://github.com/morpheuslord/backchatter/tree/main/docs/server). `PROTOCOL.md` describes what the phone sends.
