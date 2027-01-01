"""The only way out to the internet: a small proxy that knows a short list of addresses."""

import asyncio
import os
import socket
from urllib.parse import urlsplit

ALLOWED = {"api.anthropic.com", "api.openai.com", "generativelanguage.googleapis.com", "celestrak.org", "www.celestrak.org", "tiles.openfreemap.org"}
if os.environ.get("CF_ACCESS_TEAM"):
    ALLOWED.add(f"{os.environ['CF_ACCESS_TEAM']}.cloudflareaccess.com")
OLLAMA = urlsplit(os.environ.get("OLLAMA_URL", ""))


def allowed(host: str, port: int) -> bool:
    return (host in ALLOWED and port == 443) or (bool(OLLAMA.hostname) and host == OLLAMA.hostname and port == (OLLAMA.port or 80))


def why(host: str, e: Exception) -> str:
    """What to tell the page. It goes in the status line, which is where the client looks."""
    if isinstance(e, socket.gaierror):
        return f"the name {host} could not be looked up, so check this machine's DNS"
    if isinstance(e, TimeoutError):
        return f"{host} did not answer within 20 seconds, so it or your network may be blocking this server"
    if isinstance(e, ConnectionRefusedError):
        return f"{host} refused the connection"
    return f"{host} could not be reached: {getattr(e, 'strerror', None) or type(e).__name__}"


async def pipe(r, w):
    try:
        while data := await r.read(65536):
            w.write(data)
            await w.drain()
    except (ConnectionError, asyncio.CancelledError):
        pass
    finally:
        w.close()


async def handle(r, w):
    host = "the address"
    try:
        head = await asyncio.wait_for(r.readuntil(b"\r\n\r\n"), 20)
        method, target, version = head.split(b"\r\n", 1)[0].decode("latin1").split(" ")
        if method == "CONNECT":
            host, _, port = target.rpartition(":")
            first = b""
        else:
            u = urlsplit(target)
            host, port = u.hostname or "", u.port or 80
            path = (u.path or "/") + (f"?{u.query}" if u.query else "")
            lines = [x for x in head.split(b"\r\n")[1:] if not x.lower().startswith((b"proxy-", b"connection:"))]
            first = f"{method} {path} {version}\r\nConnection: close\r\n".encode() + b"\r\n".join(lines)
        if not allowed(host.lower(), int(port)):
            print(f"refused {host}:{port}", flush=True)
            w.write(b"HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
            await w.drain()
            return w.close()
        r2, w2 = await asyncio.wait_for(asyncio.open_connection(host, int(port), happy_eyeballs_delay=0.3), 20)
        if method == "CONNECT":
            w.write(b"HTTP/1.1 200 OK\r\n\r\n")
        else:
            w2.write(first)
        await asyncio.gather(pipe(r, w2), pipe(r2, w))
    except (ValueError, OSError, TimeoutError, asyncio.IncompleteReadError, asyncio.LimitOverrunError) as e:
        print(f"{host}: {e!r}", flush=True)
        try:
            w.write(f"HTTP/1.1 502 {why(host, e)}".encode("ascii", "replace") + b"\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
        finally:
            w.close()


async def main():
    async with await asyncio.start_server(handle, "0.0.0.0", 8888) as s:  # noqa: S104 - internal network only
        await s.serve_forever()


if __name__ == "__main__":
    asyncio.run(main())
