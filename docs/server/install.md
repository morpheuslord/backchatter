# Install the server

You need a Linux machine that stays on, Docker with Compose, a domain at Cloudflare, and a Cloudflare Tunnel. The server opens no port on the machine: everything comes in through the tunnel.

!!! note "No release yet"

    Until version 1.0.0 is published, [build the containers yourself](#before-the-first-release). The server hasn't been run on ARM machines or behind a real Cloudflare Tunnel yet.

## Start it

1. In Cloudflare, create a tunnel and copy its token. Add your domain as its public hostname, with the service `http://caddy:8080`.

2. Download `backchatter-server-<version>.tar.gz` from the [releases page](https://github.com/morpheuslord/backchatter/releases) and unpack it:

    ```sh
    tar -xzf backchatter-server-1.0.0.tar.gz
    cd backchatter-server
    cp .env.example .env
    ```

3. Open `.env` and fill in two values:

    | Variable | Value |
    |---|---|
    | `DOMAIN` | The name you will open in the browser, such as `chatter.example.com`. Passkeys are tied to it, so choose once |
    | `TUNNEL_TOKEN` | The tunnel's token |

4. Start the server and read the setup code:

    ```sh
    docker compose up -d
    docker compose logs api | grep "Setup code"
    ```

5. Open `https://` and your domain, and [create your passkey](sign-in.md#first-time).

The containers make the passwords they use among themselves. Anyone who finds the address sees only the sign-in page.

## What Cloudflare can see

Cloudflare ends the browser's encryption at its edge, so it can see the pages you open. Records from the phone are encrypted to your server first, and Cloudflare can't read those on their way in.

`CONTENTS_THROUGH_TUNNEL` decides about decrypted app traffic:

| Value | Effect |
|---|---|
| `true`, as in `.env.example` | You can open it through the tunnel. Cloudflare could read what you open |
| `false`, or not set | It opens only on your own network, which needs the [lab extra](#your-own-network) |

## Before the first release

Get the files from the repository, and build the containers on your machine. The first build takes a while.

```sh
git clone https://github.com/morpheuslord/backchatter
cd backchatter/server
cp .env.example .env
```

Fill in `.env` as in step 3, start with `docker compose up -d --build`, then read the setup code.

## With Komodo

1. Create a stack named `backchatter`. Give it `compose.yaml`, and the variables from `.env` as its environment.
2. Add `prepare` to the services its status check ignores. It runs once and ends.
3. Deploy, and find the setup code in the log of the `api` service.

## Extras

Name them in `COMPOSE_PROFILES`, separated by commas, such as `ai,lab`. Then run `docker compose up -d`.

| Extra | What it adds |
|---|---|
| `ai` | [AI analysis](ai.md). Off unless you name it here |
| `lab` | The server on your own network too, without Cloudflare in between |
| `nfc` | A USB NFC reader on this machine. Not tried with a real reader yet |

### Your own network

The `lab` extra opens ports 80 and 443. Point the domain to this machine in your router or home DNS, then choose a certificate:

| `CERTIFICATE` | What it means |
|---|---|
| `internal`, the default | The server makes its own certificate, and you tell each browser and phone to trust it |
| `cloudflare` | Every browser accepts it. Needs an API token that may edit DNS for this zone only, in `CF_API_TOKEN` |

Fetch the `internal` one to install it on your devices:

```sh
docker compose cp lab:/data/caddy/pki/authorities/local/root.crt .
```

With `SETUP_ON_LAB_ONLY=true`, the first setup and recovery codes work only on this network.

### Cloudflare Access

An extra lock in front of the sign-in page. With it, the server refuses every page request that Access didn't sign.

1. Create an Access application for your domain that lets only you in.
2. Create a second one for the path `/ingest` with a bypass policy. Without it, the phone can't deliver anything.
3. Set `CF_ACCESS_TEAM` to the part before `.cloudflareaccess.com`, and `CF_ACCESS_AUD` to the first application's audience tag.

## Streets on the map

The maps show only coastlines at first. Download streets for your area once, with its west, south, east and north edges:

```sh
scripts/get-map.sh 76.8,12.7,78.0,13.3
```

A city takes about 50 to 300 MB. The script saves it in `maps` next to `compose.yaml`. If you changed `DATA_DIR`, move the file to the `maps` folder there.

## Update

Set `VERSION` in `.env` to the new release, then run:

```sh
docker compose pull && docker compose up -d
```

## Other options

| Variable | What it does |
|---|---|
| `TZ` | Time zone for the nightly jobs, such as `Asia/Kolkata`. Default `UTC` |
| `DATA_DIR` | Folder that holds `maps` and `backups`. Default: next to `compose.yaml` |
| `BACKUP_RECIPIENT` | Turns on [backups](data.md#backups) |
| `OLLAMA_URL` | Your Ollama server. On this same machine: `http://host.docker.internal:11434` |
| `OLLAMA_CONTEXT` | Tokens the model may hold at once. Default `64000`. Lower it if the model doesn't fit in video memory |
| `BIND` | With `lab`: listen on one address of this machine only |

After any change to `.env`, run `docker compose up -d` again.

## What it contacts

The server's own code reaches the internet through a small proxy with a fixed list:

- `celestrak.org`, for satellite orbits
- `api.anthropic.com`, `api.openai.com` and `generativelanguage.googleapis.com`, used only if you add a key for that provider
- your own Cloudflare Access address, if you set one
- your Ollama server

Everything else is refused and logged. The tunnel contacts Cloudflare separately. So does the `lab` front door, if you chose the `cloudflare` certificate.
