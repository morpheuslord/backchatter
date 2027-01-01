"""Streets for the maps, square by square from OpenFreeMap, kept on this server. Only squares someone looks at are fetched."""

import asyncio
import gzip
import json
import os
import re
import time

import httpx
from fastapi import APIRouter, HTTPException, Response

from . import config, db

router = APIRouter(prefix="/api/map")
SOURCE, AGENT, MAX_ZOOM, KEEP = "https://tiles.openfreemap.org", "BackchatterServer/1.0", 14, 60 * 86400
client = httpx.AsyncClient(timeout=25, headers={"User-Agent": AGENT})
few = asyncio.Semaphore(4)


def reason(e: Exception) -> str:
    """The egress proxy puts what went wrong in its status line."""
    if isinstance(e, httpx.HTTPStatusError):
        return f"{e.request.url.host} answered {e.response.status_code}"
    return re.sub(r"^\d{3} ", "", str(e)) or type(e).__name__


async def week() -> str:
    """OpenFreeMap puts each week's map under a new name and says here which one is current. Only that name is kept."""
    if (have := await db.redis.get("map:week")) and re.fullmatch(r"[0-9A-Za-z_]{1,40}", have.decode()):
        return have.decode()
    r = await client.get(f"{SOURCE}/planet")
    r.raise_for_status()
    at = re.fullmatch(re.escape(SOURCE) + r"/planet/([0-9A-Za-z_]{1,40})/\{z\}/\{x\}/\{y\}\.pbf", r.json()["tiles"][0])
    if not at:
        raise httpx.RequestError("OpenFreeMap named an address we don't know")
    await db.redis.set("map:week", at[1], ex=86400)
    return at[1]


async def fetch(z: int, x: int, y: int) -> bytes:
    if down := await db.redis.get("map:down"):
        raise HTTPException(503, down.decode())
    col, row, zoom = str(x), str(y), str(z)
    if not (col.isdecimal() and row.isdecimal() and zoom.isdecimal()):
        raise HTTPException(404, "There is no such square")
    try:
        async with few:
            r = await client.get(f"{SOURCE}/planet/{await week()}/{zoom}/{col}/{row}.pbf")
        if r.status_code not in (204, 404):  # both mean an empty square
            r.raise_for_status()
            return r.content
        return b""
    except (httpx.HTTPError, KeyError, IndexError, TypeError, json.JSONDecodeError) as e:
        await db.redis.delete("map:week")
        await db.redis.set("map:down", reason(e), ex=60)
        raise HTTPException(503, reason(e)) from e


def _keep(path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    part = path.with_suffix(f".{os.getpid()}.part")
    part.write_bytes(data)
    part.replace(path)


@router.get("/state")
async def state():
    down = await db.redis.get("map:down")
    return {"on": config.STREET_MAP, "why": down.decode() if down else None}


@router.get("/{z}/{x}/{y}")
async def square(z: int, x: int, y: int):
    if not (0 <= z <= MAX_ZOOM and 0 <= x < 2**z and 0 <= y < 2**z):
        raise HTTPException(404, "There is no such square")
    path = config.MAP / str(z) / str(x) / f"{y}.gz"
    have = await asyncio.to_thread(lambda: (path.read_bytes(), time.time() - path.stat().st_mtime) if path.exists() else None)
    if config.STREET_MAP and (not have or have[1] > KEEP):
        try:
            have = (gzip.compress(await fetch(z, x, y), 6), 0)
            await asyncio.to_thread(_keep, path, have[0])
        except HTTPException:
            if not have:
                raise
    if not have:
        raise HTTPException(404, "Streets are turned off")
    return Response(have[0], media_type="application/x-protobuf", headers={"Content-Encoding": "gzip", "Cache-Control": "private, max-age=86400"})


def tidy(most: int = 1_000_000_000) -> None:
    """Keep the newest gigabyte."""
    files = sorted(((s := f.stat()).st_mtime, s.st_size, f) for f in config.MAP.rglob("*.gz"))
    size = sum(f[1] for f in files)
    for _, n, f in files:
        if size <= most:
            break
        f.unlink(missing_ok=True)
        size -= n
