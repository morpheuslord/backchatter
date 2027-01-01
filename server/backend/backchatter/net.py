"""How a request reached the server: over the lab network, or through the Cloudflare tunnel.

Caddy is the only way in. It overwrites these headers on both of its listeners, so a visitor can't choose them.
"""

import hmac

from starlette.requests import HTTPConnection

from . import config


def _ours(c: HTTPConnection) -> bool:
    return not config.PROXY_SECRET or hmac.compare_digest(
        c.headers.get("x-proxy-secret", "").encode(), config.PROXY_SECRET.encode())


def route_of(c: HTTPConnection) -> str:
    """`lab` or `tunnel`. Anything that can't prove it came through Caddy counts as the tunnel."""
    return "lab" if _ours(c) and c.headers.get("x-bc-route", "lab") == "lab" else "tunnel"


def address_of(c: HTTPConnection) -> str:
    if _ours(c) and (a := c.headers.get("x-bc-address")):
        return a[:64]
    return c.client.host if c.client else ""
