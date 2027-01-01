"""How a request reached the server.

lab     over the lab service, with a certificate for the domain
lan     a browser at this machine's own address over HTTPS, such as https://192.168.1.5:3443
plain   the same without HTTPS, such as http://192.168.1.5:3333. Only for phones, which encrypt what they send themselves
tunnel  under the domain, which is how Cloudflare hands requests on, everything another proxy passed on, and the rest

Caddy is the only way in. It overwrites the X-BC- headers on each of its listeners, so a visitor can't choose them.
"""

import hmac
import ipaddress

from fastapi import HTTPException
from starlette.requests import HTTPConnection

from . import config, db


def _ours(c: HTTPConnection) -> bool:
    return bool(config.PROXY_SECRET) and hmac.compare_digest(
        c.headers.get("x-proxy-secret", "").encode(), config.PROXY_SECRET.encode())


def _ip(text: str) -> ipaddress.IPv4Address | ipaddress.IPv6Address | None:
    try:
        return ipaddress.ip_address(text.strip("[]"))
    except ValueError:
        return None


def _plain(host: str, usual: int = 80) -> tuple[ipaddress.IPv4Address | ipaddress.IPv6Address, int] | None:
    """The address and port, if this is a bare local IP address and not a name."""
    name, _, port = (host, "", str(usual)) if host.endswith("]") or _ip(host) else host.rpartition(":")
    ip = _ip(name)
    return (ip, int(port)) if ip and not ip.is_global and port.isdecimal() and int(port) < 65536 else None


def at_home(host: str) -> bool:
    """A bare local IP address, with or without a port."""
    return _plain(host) is not None


def same_address(origin: str, c: HTTPConnection) -> bool:
    """Whether a page at our own address sent this. Compares the numbers of both, never their text."""
    here = _plain(c.headers.get("host", ""), 443)
    return origin.startswith("https://") and here is not None and _plain(origin.removeprefix("https://"), 443) == here


def phone_address(c: HTTPConnection) -> str | None:
    """Where phones find this machine at home: the address in use now, with the port that is open for them."""
    at = _plain(c.headers.get("host", ""))
    return f"http://{f'[{at[0]}]' if at[0].version == 6 else at[0]}:{config.PORT}" if at else None


def _at_plain_address(c: HTTPConnection) -> bool:
    """The address bar holds a bare local IP address, and both ends are local. Cloudflare always names the domain and the
    visitor, so nothing from outside looks like this. A name never counts, because a web page could point one here."""
    if "cf-connecting-ip" in c.headers or "cf-ray" in c.headers:
        return False
    return at_home(c.headers.get("host", "")) and at_home(c.headers.get("x-bc-address", ""))


def route_of(c: HTTPConnection) -> str:
    """Anything that can't prove it came through Caddy counts as the tunnel, which is trusted least."""
    door = c.headers.get("x-bc-route") if _ours(c) else None
    if door == "lab":
        return "lab"
    return {"home": "lan", "front": "plain"}.get(door or "", "tunnel") if _at_plain_address(c) else "tunnel"


def _sender(c: HTTPConnection) -> tuple[str, str]:
    """Who sent this, and who passed it on. Anyone on the LAN can claim to be Cloudflare, so the second is kept too."""
    peer = (c.headers.get("x-bc-address", "") if _ours(c) else c.client.host if c.client else "")[:45]
    if c.headers.get("x-bc-route") != "lab" and (ip := _ip(c.headers.get("cf-connecting-ip", ""))):
        return str(ip), peer
    return peer, ""


def address_of(c: HTTPConnection) -> str:
    """For the log and the list of browsers."""
    who, by = _sender(c)
    return f"{who} via {by}" if by else who


def visitor(c: HTTPConnection) -> str:
    """Who to count tries for. One visitor usually holds a whole /64 of IPv6, so that counts as one."""
    a = _sender(c)[0]
    ip = _ip(a)
    if not ip:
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
