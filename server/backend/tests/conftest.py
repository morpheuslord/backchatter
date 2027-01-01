"""The tests start the real services against a real Postgres and Redis.

TEST_DATABASE_URL (a server where databases may be created) and TEST_REDIS_URL choose them.
"""

import os
import socket
import subprocess
import sys
import time
import uuid

import httpx
import psycopg
import pytest
import redis

ADMIN = os.environ.get("TEST_DATABASE_URL", "postgresql://postgres:test@localhost:55432/postgres")
REDIS = os.environ.get("TEST_REDIS_URL", "redis://localhost:56379/9")
ORIGIN = "http://localhost:3000"
SECRET = "only-caddy-knows"
LAB = {"X-Proxy-Secret": SECRET, "X-BC-Route": "lab", "X-BC-Address": "192.168.1.20"}


def inside(imports: str, *lines: str) -> None:
    """Run a few lines as one of the server's own services would."""
    body = "\n".join(f"        {x}" for x in lines)
    code = f"import asyncio\nfrom backchatter import db\n{imports}\nasync def go():\n    async with db.lifespan():\n{body}\nasyncio.run(go())"
    subprocess.run([sys.executable, "-c", code], check=True, timeout=60)


def free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


@pytest.fixture(scope="session")
def env(tmp_path_factory):
    name = f"bc_{uuid.uuid4().hex[:8]}"
    with psycopg.connect(ADMIN, autocommit=True) as c:
        c.execute(f"CREATE DATABASE {name}")
    redis.from_url(REDIS).flushdb()
    data = tmp_path_factory.mktemp("data")
    values = {"DATABASE_URL": ADMIN.rsplit("/", 1)[0] + f"/{name}", "REDIS_URL": REDIS, "DATA_DIR": str(data), "ORIGIN": ORIGIN,
              "PROXY_SECRET": SECRET, "OLLAMA_URL": "http://127.0.0.1:9"}
    os.environ.update(values)
    yield values
    with psycopg.connect(ADMIN, autocommit=True) as c:
        c.execute(f"DROP DATABASE {name} WITH (FORCE)")


@pytest.fixture(scope="session")
def services(env, tmp_path_factory):
    logs, procs, urls = tmp_path_factory.mktemp("logs"), [], {}
    for name in ("api", "ingest"):
        port = free_port()
        out = open(logs / f"{name}.log", "wb")
        procs.append(subprocess.Popen([sys.executable, "-m", "uvicorn", f"backchatter.{name}:app", "--port", str(port)],
                                      env={**os.environ, "PYTHONUNBUFFERED": "1"}, stdout=out, stderr=out))
        urls[name], urls[f"{name}_log"] = f"http://127.0.0.1:{port}", logs / f"{name}.log"
    for name, path in (("api", "/api/health"), ("ingest", "/ingest/v1/health")):
        for _ in range(100):
            try:
                httpx.get(urls[name] + path).raise_for_status()
                break
            except httpx.HTTPError:
                time.sleep(0.2)
        else:
            raise RuntimeError(urls[f"{name}_log"].read_text())
    yield urls
    for p in procs:
        p.terminate()
        p.wait(10)
    for name in ("api", "ingest"):
        text = urls[f"{name}_log"].read_text()
        assert "Traceback" not in text, text[-6000:]


@pytest.fixture(scope="session")
def owner(services):
    """A signed-in browser, made through the real first-time setup."""
    import re

    from .passkey import Passkey

    web = httpx.Client(base_url=services["api"], headers={**LAB, "Origin": ORIGIN, "User-Agent": "Mozilla/5.0 (X11; Linux) Chrome/140 Safari/537"}, timeout=60)
    code = re.search(r"Setup code: (\S+)", services["api_log"].read_text())[1]
    assert web.post("/api/auth/setup/begin", json={"code": "0000-0000-0000-0000"}).status_code == 403
    o = web.post("/api/auth/setup/begin", json={"code": code}).json()
    web.passkey = Passkey(ORIGIN)
    r = web.post("/api/auth/setup/finish", json={"ticket": o["ticket"], "credential": web.passkey.create(o["options"]), "name": "Test key", "days": 30})
    assert r.status_code == 200, r.text
    web.secrets = r.json()
    return web


@pytest.fixture(scope="session")
def phone(services, owner):
    from .phone import Phone

    p = Phone(services["ingest"], headers=LAB)
    qr = owner.post("/api/devices/code").json()
    digits = p.pair(qr)
    pending = next(d for d in owner.get("/api/devices").json() if d["id"] == p.device)
    assert pending["state"] == "pending" and pending["digits"] == digits
    assert p.send([]).status_code == 409  # not before the owner confirms
    assert owner.patch(f"/api/devices/{p.device}", json={"confirm": True}).status_code == 200
    return p
