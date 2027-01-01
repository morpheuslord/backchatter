# Backchatter server

Keeps what the phone sends: the long history, maps, radio recordings, NFC tags and AI analysis. It runs on your own machine with Docker.

## On the lab network

Needs Docker with Compose, and a name for the server (`DOMAIN`) that points to this machine, in your DNS or router.

```sh
scripts/setup.sh                 # makes .env with fresh secrets
nano .env                        # DOMAIN, and how to get a certificate
docker compose up -d
docker compose logs api | grep "Setup code"
```

Open `https://<DOMAIN>`, enter the setup code and create your passkey. Then pair the phone under Devices.

**Certificate.** `CERTIFICATE=cloudflare` gets a public one without opening a port, if the domain's DNS is at Cloudflare. It needs an API token with Zone > DNS > Edit for that zone in `CF_API_TOKEN`. `CERTIFICATE=internal` makes one here, which every browser and phone must be told to trust:

```sh
docker compose cp caddy:/data/caddy/pki/authorities/local/root.crt .
```

## From outside, through Cloudflare

1. Create a tunnel in Cloudflare Zero Trust. Its public hostname is `DOMAIN`, its service is `http://caddy:8080`.
2. Create an Access application for the same hostname, with a policy that lets in only you.
3. In `.env`, set `TUNNEL_TOKEN`, `CF_ACCESS_TEAM` and `CF_ACCESS_AUD`.
4. `docker compose --profile tunnel up -d`

Without the two Access values, everything that comes through the tunnel is refused.

## Optional

| What | How |
|---|---|
| Streets on the maps | `scripts/get-map.sh 76.8,12.7,78.0,13.3` (west, south, east, north) |
| AI with Ollama | `OLLAMA_URL` in `.env`, then choose the model under Analysis |
| AI with Claude, OpenAI or Gemini | add the key under Analysis. It is stored on this server and never shown again |
| Nightly encrypted backups | `scripts/backup-key.sh`, then `docker compose up -d` |
| Restore | `scripts/restore.sh backups/<file>.tar.age key.txt` |
| USB NFC reader | `docker compose --profile nfc up -d` |

If the machine's own NFC driver holds the reader, stop it from loading: put `blacklist pn533_usb` and `blacklist pn533` in `/etc/modprobe.d/nfc.conf` and restart.

## Updating

Set `VERSION` in `.env` to the release, then:

```sh
docker compose pull && docker compose up -d
```

More in [docs/server](https://github.com/morpheuslord/backchatter/tree/main/docs/server). `PROTOCOL.md` describes what the phone sends.
