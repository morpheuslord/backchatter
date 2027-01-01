# Install the server

You need a Linux machine that stays on, Docker with Compose, a domain at Cloudflare, and a Cloudflare Tunnel. The server answers at one plain address on your network, and the tunnel points to that same address.

!!! note "No release yet"

    Until version 1.0.0 is published, [build the containers yourself](#before-the-first-release). The pre-release `v1.0.0-dev1` works through the tunnel, but doesn't have the address on your network described here. The server hasn't been run on ARM machines yet.

## Start it

1. Download `backchatter-server-<version>.tar.gz` from the [releases page](https://github.com/morpheuslord/backchatter/releases) and unpack it:

    ```sh
    tar -xzf backchatter-server-1.0.0.tar.gz
    cd backchatter-server
    cp .env.example .env
    ```

2. Open `.env` and set `DOMAIN` to the name you will open in the browser, such as `chatter.example.com`. Passkeys are tied to it, so choose once.

3. Start the server and read the setup code:

    ```sh
    docker compose up -d
    docker compose logs api | grep "Setup code"
    ```

    It now answers at port 3333 of the machine, for example `http://192.168.1.5:3333`.

4. In your Cloudflare Tunnel, add a public hostname:

    | Field | Value |
    |---|---|
    | Hostname | Your domain |
    | Service | `http://192.168.1.5:3333`, with your machine's address |

    Use the address, not a container's name, and `http`, not `https`.

5. Open `https://` and your domain, and [create your passkey](sign-in.md#first-time). Then [pair your phone](index.md#pair-your-phone).

The containers make the passwords they use among themselves.

!!! tip "No cloudflared yet?"

    Put a tunnel's token in `TUNNEL_TOKEN`, and the server runs its own. Leave it empty if cloudflared already runs somewhere. Don't reuse the token of a tunnel that runs elsewhere: Cloudflare would spread all its sites over both machines.

## At home and from outside

Both addresses work at the same time and show the same data.

| | Your domain | `http://192.168.1.5:3333` |
|---|---|---|
| Sign in with | Passkey, then the phone for a new browser | The paired phone, or a recovery code |
| First setup, new passkeys, new phones, AI keys, new recovery codes | <span class="is-ok">Yes</span> | <span class="is-no">No</span> |
| Decrypted contents | <span class="is-ok">Yes,</span> unless `CONTENTS_THROUGH_TUNNEL` is `false` | <span class="is-no">No</span> |
| Everything else | <span class="is-ok">Yes</span> | <span class="is-ok">Yes</span> |

Browsers allow passkeys only at a name with https, so at the plain address the phone signs you in.

!!! danger "Don't forward port 3333 to the internet"

    The plain address is meant for your own network. From outside, use the domain.

## Who can read what

| Way | Who can read along |
|---|---|
| Your domain, through the tunnel | Cloudflare. It ends the encryption at its edge, so it can read every page you open, including decrypted contents |
| The plain address | Anyone who can listen on your network. Nothing is encrypted there |
| What the phone sends | Only your server. It is encrypted and signed before it leaves the phone |

Someone who listens at the plain address could also use your session while posing as your device. That session doesn't work at the domain, and it can't add a passkey or a phone. Other web services on the same machine receive its cookie too. On a network you don't trust, use the domain.

`CONTENTS_THROUGH_TUNNEL` decides about decrypted app traffic:

| Value | Effect |
|---|---|
| `true`, as in `.env.example` | You can open it at your domain. Cloudflare could read what you open |
| `false`, or not set | It opens only with the [lab extra](#your-domain-at-home) |

## Before the first release

Get the files from the repository, and build the containers on your machine. The first build takes a while.

```sh
git clone https://github.com/morpheuslord/backchatter
cd backchatter/server
cp .env.example .env
```

Set `DOMAIN` as in step 2, start with `docker compose up -d --build`, then go on from the setup code in step 3.

## With Komodo

1. Create a stack named `backchatter`. Give it `compose.yaml`, and the variables from `.env` as its environment.
2. Add `prepare` to the services its status check ignores. It runs once and ends.
3. Deploy, and find the setup code in the log of the `api` service.

## Extras

Name them in `COMPOSE_PROFILES`, separated by commas, such as `ai,lab`. Then run `docker compose up -d`.

| Extra | What it adds |
|---|---|
| `ai` | [AI analysis](ai.md). Off unless you name it here |
| `lab` | Your domain on your own network too, with a certificate. Passkeys and decrypted contents then work at home without Cloudflare |
| `nfc` | A USB NFC reader on this machine. Not tried with a real reader yet |

### Your domain at home

The `lab` extra opens ports 80 and 443. Point the domain to this machine in your router or home DNS, then choose a certificate:

| `CERTIFICATE` | What it means |
|---|---|
| `internal`, the default | The server makes its own certificate, and you tell each browser and phone to trust it |
| `cloudflare` | Every browser accepts it. Needs an API token that may edit DNS for this zone only, in `CF_API_TOKEN` |

Fetch the `internal` one to install it on your devices:

```sh
docker compose cp lab:/data/caddy/pki/authorities/local/root.crt .
```

With `SETUP_ON_LAB_ONLY=true`, the first setup and recovery codes work only this way.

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

A city takes about 50 to 300 MB. The script saves it in the `maps` folder.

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
| `PORT` | The port on your network. Default `3333` |
| `BIND` | Listen on one address of this machine only, such as `192.168.1.5` |

After any change to `.env`, run `docker compose up -d` again.

## What it contacts

The server's own code reaches the internet through a small proxy with a fixed list:

- `celestrak.org`, for satellite orbits
- `api.anthropic.com`, `api.openai.com` and `generativelanguage.googleapis.com`, used only if you add a key for that provider
- your own Cloudflare Access address, if you set one
- your Ollama server

Everything else is refused and logged. The tunnel contacts Cloudflare separately. So does the `lab` front door, if you chose the `cloudflare` certificate.
