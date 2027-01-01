# Install the server

You need a Linux machine that stays on, Docker with Compose, and a domain name you control.

!!! note "No release yet"

    Until version 1.0.0 is published, build the server yourself, as described under [Before the first release](#before-the-first-release). It hasn't been run on ARM machines or behind a real Cloudflare Tunnel yet.

## On your network

1. Download `backchatter-server-<version>.tar.gz` from the [releases page](https://github.com/morpheuslord/backchatter/releases), unpack it and create the secrets:

    ```sh
    tar -xzf backchatter-server-1.0.0.tar.gz
    cd backchatter-server
    scripts/setup.sh
    ```

2. Open `.env`. Set `DOMAIN` to the name you will open in the browser, such as `chatter.example.com`. Passkeys are tied to it, so choose once.

3. In `.env`, choose a certificate:

    | `CERTIFICATE` | When to use it |
    |---|---|
    | `cloudflare` | Your domain's DNS is at Cloudflare. Create an API token that may edit DNS for this zone only, and put it in `CF_API_TOKEN`. Every browser accepts the certificate |
    | `internal` | No Cloudflare. The server makes its own certificate, and you tell each browser and phone to trust it |

4. In your router or home DNS, point the domain to this machine's address on your network.

5. Start it:

    ```sh
    docker compose up -d
    ```

6. Read the setup code, open `https://` and your domain, and [create your passkey](sign-in.md#first-time):

    ```sh
    docker compose logs api | grep "Setup code"
    ```

With `CERTIFICATE=internal`, fetch the certificate to install on your devices:

```sh
docker compose cp caddy:/data/caddy/pki/authorities/local/root.crt .
```

## Before the first release

Get the files from the repository instead, and build the containers on your machine. The first build takes a while.

```sh
git clone https://github.com/morpheuslord/backchatter
cd backchatter/server
scripts/setup.sh
```

Follow steps 2 to 4 above, start with `docker compose up -d --build`, then continue with step 6.

## Update

Set `VERSION` in `.env` to the new release, then run:

```sh
docker compose pull && docker compose up -d
```

## Streets on the map

The maps show only coastlines at first. Download streets for your area once, with its west, south, east and north edges:

```sh
scripts/get-map.sh 76.8,12.7,78.0,13.3
```

A city takes about 50 to 300 MB.

## From outside, through Cloudflare Tunnel

Use the same domain. At home it leads straight to the machine, elsewhere to Cloudflare.

1. In Cloudflare, create a tunnel. Add your domain as its public hostname, with the service `http://caddy:8080`.
2. Create an Access application for the same domain that lets only you in.
3. Fill in `.env`:

    | Variable | Value |
    |---|---|
    | `TUNNEL_TOKEN` | The tunnel's token |
    | `CF_ACCESS_TEAM` | The part before `.cloudflareaccess.com` |
    | `CF_ACCESS_AUD` | The Access application's audience tag |

4. Start the tunnel:

    ```sh
    docker compose --profile tunnel up -d
    ```

Without both Access values, the server refuses every request that comes through the tunnel. Setup and recovery codes never work through it. Decrypted contents don't open through it either, unless you set `CONTENTS_THROUGH_TUNNEL=true`.

## Options

| Variable | What it does |
|---|---|
| `TZ` | Time zone for the nightly jobs, such as `Asia/Kolkata`. Default `UTC` |
| `BIND` | Listen on one address of this machine only |
| `OLLAMA_URL` | Your Ollama server, for [AI analysis](ai.md). On this same machine: `http://host.docker.internal:11434` |
| `OLLAMA_CONTEXT` | Tokens the model may hold at once. Default `64000`. Lower it if the model doesn't fit in video memory |
| `BACKUP_RECIPIENT` | Turns on [backups](data.md#backups) |

For a USB NFC reader on this machine, add its service with `docker compose --profile nfc up -d`. It hasn't been tried with a real reader.

After any change to `.env`, run `docker compose up -d` again.

## What it contacts

The server's own code reaches the internet through a small proxy with a fixed list:

- `celestrak.org`, for satellite orbits
- `api.anthropic.com`, `api.openai.com` and `generativelanguage.googleapis.com`, used only if you add a key for that provider
- your own Cloudflare Access address, if you set one
- your Ollama server

Everything else is refused and logged. The web front door contacts Cloudflare separately for its certificate, if you chose `cloudflare`, and so does the tunnel.
