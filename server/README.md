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

With Komodo, name the stack `backchatter` and give it `compose.yaml` and the same variables.

## At home and from outside

Both work at the same time, with the same data.

| | `https://<DOMAIN>` | `https://192.168.x.x:3443` |
|---|---|---|
| Sign in with | A passkey, then the phone for a new browser | The paired phone |
| First setup, recovery codes, adding or removing passkeys and phones, AI keys | Yes | No |
| Decrypted contents | Yes, unless `CONTENTS_THROUGH_TUNNEL=false` | No |
| Everything else | Yes | Yes |

Browsers allow passkeys only at a name, never at a bare address. That's why the phone signs you in at home.

The server makes the certificate for the address at home itself, so the browser warns once. Accept it, or set `LAN_ADDRESS` in `.env` to this machine's address, download the certificate under Access and install it. Then there is no warning. Keep the Docker volume `home-certificate` to yourself: with the key in it, someone could pose as any site to a browser that trusts the certificate.

Port 3333 is for cloudflared and the phone. A browser that opens it at the bare address is sent to port 3443.

## Who can read what

**Through the tunnel**, Cloudflare ends the encryption at its edge. It can read everything your browser shows and sends: app names, servers, places, all of it, and decrypted contents when you open them.

**On your network**, pages are encrypted between your browser and the server. If you click the certificate warning away, the browser can't tell this server from someone who answers in its place. On a network you don't trust, install the certificate or use the domain. Other HTTPS services on the same machine get the session cookie too, because browsers don't tell ports apart. A session from home doesn't work at the domain, and it can't add a passkey or a phone.

**What the phone sends**, recordings and other files included, is encrypted to your server and signed, on both ways. Neither Cloudflare nor your network can read it.

Point only Cloudflare's tunnel at the server from outside. Don't forward ports 3333 and 3443 from your router to the internet. `BIND=192.168.1.5` opens them on one address of the machine only.

## Bluetooth

What the phone hears over Bluetooth is mostly other people's phones, watches and earbuds. The server deletes each record 1 day after it was heard. No setting makes that longer, and these records are in no backup, search, export, collection or AI analysis.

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
| Nightly encrypted backups | `scripts/backup-key.sh`, then `docker compose up -d` |
| Restore, also from an older version | `scripts/restore.sh backups/<file>.tar.age key.txt` |

## Maps and orbits

Both work from the first start. The image holds a world map and recent satellite orbits.

When you look at a map up close, the server fetches the streets of that square from [OpenFreeMap](https://openfreemap.org), which makes them from OpenStreetMap, and keeps them. OpenFreeMap sees your server's internet address and which squares were opened. It sees nothing about the phone, its networks or its records. `STREET_MAP=false` in `.env` turns this off.

Orbits come from CelesTrak every 6 hours. It sees only your server's address.

## Updating

Set `VERSION` in `.env` to the release, then:

```sh
docker compose pull && docker compose up -d --remove-orphans
```

Your data and keys stay, and so do sign-ins. Coming from 1.0.0-dev1, three things are different:

- Every browser signs in once more. The passkeys and paired phones still work.
- Ports 3333 and 3443 are open on all addresses of the machine, so that the phone and the browsers at home reach the server. `BIND=192.168.x.x` in `.env` opens them on that address only, and `BIND=127.0.0.1` only on the machine itself. Don't forward them to the internet.
- `--remove-orphans` takes away the stopped container of a service called `prepare`, which is no longer needed.

More in [docs/server](https://github.com/morpheuslord/backchatter/tree/main/docs/server). `PROTOCOL.md` describes what the phone sends.
