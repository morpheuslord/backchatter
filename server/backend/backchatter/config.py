"""Settings, all from the environment."""

import os
import re
from pathlib import Path
from urllib.parse import urlparse


def _bool(name: str, default: bool = False) -> bool:
    return os.environ.get(name, str(default)).lower() in ("1", "true", "yes", "on")


def _made(name: str) -> str:
    """A secret that the database container made on the first start. Each container sees only the ones it needs."""
    try:
        return Path(f"/secrets/{name}/{name}").read_text().strip()
    except OSError:
        return ""


ORIGIN = os.environ.get("ORIGIN", "http://localhost:3000").rstrip("/")
RP_ID = urlparse(ORIGIN).hostname or "localhost"
PORT = int(os.environ.get("PORT") or 3333)
HTTPS_PORT = int(os.environ.get("HTTPS_PORT") or 3443)
SECURE = ORIGIN.startswith("https://")
DATABASE_URL = os.environ.get("DATABASE_URL") or f"postgresql://backchatter:{_made('postgres')}@postgres/backchatter"
REDIS_URL = os.environ.get("REDIS_URL") or f"redis://:{_made('redis')}@redis:6379/0"

# keys/ holds the server's private keys, files/ holds recordings and bodies.
DATA = Path(os.environ.get("DATA_DIR", "/data"))
KEYS = Path(os.environ.get("KEYS_DIR", DATA / "keys"))
# The AI worker's key opens your provider keys, so in the containers it sits apart and only that worker has it.
AI_KEYS = Path(os.environ.get("AI_KEYS_DIR", KEYS))
FILES = Path(os.environ.get("FILES_DIR", DATA / "files"))
BACKUPS = Path(os.environ.get("BACKUPS_DIR", DATA / "backups"))

# Cloudflare Access, an extra lock in front of the tunnel. With either value set, a request it did not sign is refused.
CF_TEAM = os.environ.get("CF_ACCESS_TEAM", "")
CF_AUD = os.environ.get("CF_ACCESS_AUD", "")

# Caddy marks each request with the way it came in, and this secret proves the mark is Caddy's.
PROXY_SECRET = os.environ.get("PROXY_SECRET") or _made("proxy")

# The first setup and the recovery codes: true keeps them off the tunnel.
SETUP_ON_LAB_ONLY = _bool("SETUP_ON_LAB_ONLY")
# Opening decrypted contents sends their key through Cloudflare, which could read it. Your own network has no such reader.
CONTENTS_THROUGH_TUNNEL = _bool("CONTENTS_THROUGH_TUNNEL")
OLLAMA_URL = os.environ.get("OLLAMA_URL", "").rstrip("/")
# Street detail comes from OpenFreeMap, square by square as maps are opened. False leaves only the built-in world map.
STREET_MAP = _bool("STREET_MAP", True)
MAP = DATA / "map"
TRACKERS = os.environ.get("TRACKERS_FILE", "")


def settle(tmp: Path, path: Path) -> None:
    """Give a finished file its name, once it is really on the disk. Otherwise a power cut could leave an empty one behind."""
    with open(tmp, "rb") as f:
        os.fsync(f.fileno())
    os.replace(tmp, path)
    folder = os.open(path.parent, os.O_RDONLY)
    try:
        os.fsync(folder)
    finally:
        os.close(folder)


def file_path(sha: str) -> Path | None:
    """Where a phone's file is kept. None unless the name is a SHA-256, so that no name can lead out of FILES."""
    if not re.fullmatch(r"[0-9a-f]{64}", sha):
        return None
    root = os.path.realpath(FILES)
    path = os.path.realpath(os.path.join(root, sha[:2], sha))
    return Path(path) if path.startswith(root + os.sep) else None
