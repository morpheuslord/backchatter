# Backchatter server

Keeps what the phone sends: the long history, maps, radio recordings, NFC tags and AI analysis. It runs on your own machine with Docker.

## Start it

You need Docker with Compose, a domain at Cloudflare, and a tunnel. In Cloudflare, create the tunnel, copy its token, and point its public hostname to `http://caddy:8080`.

```sh
cp .env.example .env             # set DOMAIN and TUNNEL_TOKEN
docker compose up -d
docker compose logs api | grep "Setup code"
```

Open `https://<DOMAIN>`, enter the setup code and create your passkey. Then pair the phone under Devices.

That's all. The server opens no port on the machine, and makes the passwords its containers use by itself. Whoever finds the address sees only the sign-in page.

With Komodo, name the stack `backchatter` and give it `compose.yaml` and the same variables. Add `prepare` to the services its status check ignores: it runs once and ends.

## Who can read what

Cloudflare ends the encryption at its edge. Through the tunnel it can read everything your browser shows and sends: app names, servers, places, all of it. What the phone sends is encrypted to your server first, so Cloudflare can't read that on the way in. `CONTENTS_THROUGH_TUNNEL=true` lets you open decrypted app traffic through the tunnel, and then Cloudflare could read that too. Set it to `false` to open it on your own network only.

## Extras

Set them in `COMPOSE_PROFILES`, separated by commas, then run `docker compose up -d`.

| Extra | What it adds |
|---|---|
| `ai` | Analysis with Ollama (`OLLAMA_URL`), or with Claude, OpenAI or Gemini keys, which you add on the page |
| `lab` | The server on your own network too, on ports 80 and 443, without Cloudflare in between |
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
