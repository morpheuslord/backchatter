# Install the server

You need a Linux machine that stays on, Docker Engine 25 or newer with Compose, a domain at Cloudflare, and a Cloudflare Tunnel. Your domain works from everywhere. On your own network you can also open the machine's address.

!!! note "How far this was tested"

    In containers on Intel machines, and with a real phone and a real Cloudflare Tunnel on a pre-release. Nobody has run the server on an ARM machine yet.

## Start it

1. Download the newest `backchatter-server-….tar.gz` from the [releases page](https://github.com/morpheuslord/backchatter/releases) and unpack it:

    ```sh
    tar -xzf backchatter-server-*.tar.gz
    cd backchatter-server
    cp .env.example .env
    ```

2. Open `.env` and set `DOMAIN` to the name you will open in the browser, such as `chatter.example.com`. Passkeys are tied to it, so choose once.

3. Start the server and read the setup code:

    ```sh
    docker compose up -d
    docker compose logs api | grep "Setup code"
    ```

    It now answers on two ports of the machine: 3333 for the tunnel and the phone, and 3443 for browsers on your network.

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

Both work at the same time and show the same data.

| | Your domain | `https://192.168.1.5:3443` |
|---|---|---|
| Sign in with | Passkey, then the phone for a new browser | The paired phone |
| First setup, passkeys, new phones, recovery codes, AI keys | <span class="is-ok">Yes</span> | <span class="is-no">No</span> |
| Contents of decrypted requests | <span class="is-ok">Yes,</span> unless `CONTENTS_THROUGH_TUNNEL` is `false` | <span class="is-no">No</span> |
| Whole packets | <span class="is-ok">Yes,</span> unless `CONTENTS_THROUGH_TUNNEL` is `false` | <span class="is-ok">Yes</span> |
| Everything else | <span class="is-ok">Yes</span> | <span class="is-ok">Yes</span> |

Browsers allow passkeys only at a name, never at a bare address, so at home the phone signs you in.

### The certificate warning at home

The server makes the certificate for its home address itself, so the browser warns you once. Accept it, or install the certificate:

1. Set `LAN_ADDRESS` in `.env` to the machine's address, such as `192.168.1.5`, and run `docker compose up -d`.
2. At your domain, open **Access** and download the certificate.
3. Install it on the computer or phone you browse with.

Its key lies in the Docker volume `home-certificate`. Whoever has that key could pose as any site to a browser that trusts the certificate, so don't share the volume.

!!! danger "Don't forward ports 3333 and 3443 to the internet"

    From outside, only Cloudflare's tunnel should reach the server.

## Who can read what

| Way | Who can read along |
|---|---|
| Your domain, through the tunnel | Cloudflare. It ends the encryption at its edge, so it can read every page you open, including decrypted contents |
| The address at home | Nobody, if you installed the certificate. If you only accepted the warning, someone on your network could answer in the server's place |
| What the phone sends | Only your server. It is encrypted and signed before it leaves the phone |

Recordings and other files take the same ways, at home and through the tunnel. Cloudflare can see how large they are and when they were sent, but can't read them. To accept files only at home, turn off **Accept recordings through the tunnel** under **Cleaning**.

A session from home doesn't work at the domain, and it can't add a passkey or a phone. Other web services on the same machine receive its cookie too, because browsers don't tell ports apart. On a network you don't trust, install the certificate or use the domain.

`CONTENTS_THROUGH_TUNNEL` decides about decrypted requests and whole packets:

| Value | Effect |
|---|---|
| `true`, as in `.env.example` | You can open them at your domain. Cloudflare could read what you open |
| `false`, or not set | Decrypted requests open only with the [lab extra](#your-domain-at-home). Whole packets open there and at the home address |

## Build the containers yourself

This runs the newest code instead of a release. Get the files from the repository, and build on your machine. The first build takes a while.

```sh
git clone https://github.com/morpheuslord/backchatter
cd backchatter/server
cp .env.example .env
```

Set `DOMAIN` as in step 2, start with `docker compose up -d --build`, then go on from the setup code in step 3.

## With Komodo

1. Create a stack named `backchatter`. Give it `compose.yaml`, and the variables from `.env` as its environment.
2. Deploy, and find the setup code in the log of the `api` service.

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

## Maps and orbits

A world map and recent satellite orbits are built in. When you look at a place up close, the server fetches the streets of that square from [OpenFreeMap](https://openfreemap.org) and keeps them for 60 days.

OpenFreeMap sees your server's internet address and which squares you opened. It gets nothing about the phone or its records. `STREET_MAP=false` turns this off.

Newer orbits come from CelesTrak every 6 hours. It sees only your server's address.

## Update

Set `VERSION` in `.env` to the new release, then run:

```sh
docker compose pull && docker compose up -d --remove-orphans
```

Your data and keys stay. The app and the server can be updated in any order.

A server on 1.0.0 takes files only at home, unless you turn on **Accept recordings through the tunnel** under **Cleaning**. After the update, it takes them from anywhere. A phone that was refused can take up to an hour to try again.

If you come from `v1.0.0-dev1`, every browser signs in once more, and ports 3333 and 3443 open on all addresses of the machine. `BIND` in `.env` narrows that to one address.

## Other options

| Variable | What it does |
|---|---|
| `TZ` | Time zone for the nightly jobs, such as `Asia/Kolkata`. Default `UTC` |
| `DATA_DIR` | Folder that holds `backups`. Default: next to `compose.yaml` |
| `BACKUP_RECIPIENT` | Turns on [backups](data.md#backups) |
| `OLLAMA_URL` | Your Ollama server. On this same machine: `http://host.docker.internal:11434` |
| `OLLAMA_CONTEXT` | Tokens the model may hold at once. Default `64000`. Lower it if the model doesn't fit in video memory |
| `PORT` | The port for the tunnel and the phone. Default `3333` |
| `HTTPS_PORT` | The port for browsers at home. Default `3443` |
| `LAN_ADDRESS` | The machine's address, so that the [certificate at home](#the-certificate-warning-at-home) names it |
| `STREET_MAP` | `false` never fetches streets |
| `BIND` | Listen on one address of this machine only, such as `192.168.1.5` |

After any change to `.env`, run `docker compose up -d` again.

## What it contacts

The server's own code reaches the internet through a small proxy with a fixed list:

- `celestrak.org`, for satellite orbits
- `tiles.openfreemap.org`, for streets on the maps
- `api.anthropic.com`, `api.openai.com` and `generativelanguage.googleapis.com`, used only if you add a key for that provider
- your own Cloudflare Access address, if you set one
- your Ollama server

Everything else is refused and logged. The tunnel contacts Cloudflare separately. So does the `lab` front door, if you chose the `cloudflare` certificate.
