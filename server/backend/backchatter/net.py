"""How a request reached the server: over the lab network, or through the Cloudflare tunnel.

Caddy is the only way in. It overwrites these headers on both of its listeners, so a visitor can't choose them.
"""

import hmac
import ipaddress

from fastapi import HTTPException
from starlette.requests import HTTPConnection

from . import config, db


def _ours(c: HTTPConnection) -> bool:
    return bool(config.PROXY_SECRET) and hmac.compare_digest(
        c.headers.get("x-proxy-secret", "").encode(), config.PROXY_SECRET.encode())


def route_of(c: HTTPConnection) -> str:
    """`lab` or `tunnel`. Anything that can't prove it came through Caddy counts as the tunnel."""
    return "lab" if _ours(c) and c.headers.get("x-bc-route") == "lab" else "tunnel"


def address_of(c: HTTPConnection) -> str:
    if _ours(c) and (a := c.headers.get("x-bc-address")):
        return a[:64]
    return c.client.host if c.client else ""


def visitor(c: HTTPConnection) -> str:
    """Who to count tries for. One visitor usually holds a whole /64 of IPv6, so that counts as one."""
    a = address_of(c)
    try:
        ip = ipaddress.ip_address(a)
    except ValueError:
        return a
    if ip.version == 6 and ip.ipv4_mapped:
        return str(ip.ipv4_mapped)
    return str(ipaddress.ip_network((ip, 64), strict=False)) if ip.version == 6 else a


async def limit(key: str, most: int, seconds: int) -> None:
    """Count a try. The count and its end are set together, so nobody stays blocked for good."""
    async with db.redis.pipeline(transaction=True) as p:
        n, _ = await p.incr(f"limit:{key}").expire(f"limit:{key}", seconds, nx=True).execute()
    if n > most:
        raise HTTPException(429, f"Too many tries. Wait {seconds // 60} minutes.")
