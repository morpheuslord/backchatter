# Install the server

!!! warning "The container setup isn't published yet"

    The steps for your lab and for Cloudflare Tunnel will be here once they have been tested from a clean machine. The settings below already match the code.

## Settings

All of them are environment variables.

| Variable | What it is |
|---|---|
| `ORIGIN` | The address you open in the browser, such as `https://chatter.example.com`. Passkeys are tied to it, so pick it once |
| `LAN_ADDRESS` | The server's address on your network |
| `PROXY_SECRET` | Proves to the server that a request came through its own front door |
| `DATABASE_URL` | Postgres, with PostGIS |
| `REDIS_URL` | Redis |
| `DATA_DIR` | Where keys, files and backups live. Default `/data` |
| `CF_ACCESS_TEAM` | Your Cloudflare Access team name |
| `CF_ACCESS_AUD` | The Access application's audience tag. Without both of these, every request through the tunnel is refused |
| `CONTENTS_THROUGH_TUNNEL` | Whether decrypted contents may be opened away from home. Default `false` |
| `OLLAMA_URL` | Your Ollama server, for [AI analysis](ai.md) |
| `OLLAMA_CONTEXT` | How much text the model reads at once, in tokens. Default `64000` |
| `BACKUP_RECIPIENT` | The public [age](https://age-encryption.org) key that backups are encrypted to. Backups stay off without it |

## What it contacts

Server code reaches the internet through a small proxy with a fixed list:

- `celestrak.org`, for satellite orbits
- `api.anthropic.com`, `api.openai.com` and `generativelanguage.googleapis.com`, used only if you add a key for that provider
- your own Cloudflare Access address, if you set one
- your Ollama server

Everything else is refused and logged.
