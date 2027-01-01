"""Bluetooth devices the phone hears. Every record goes 1 day after it was heard, and no setting changes that.

The rows live in `ble_rows`, which backups leave out. Read them only through the view `ble`, which hides what is past the day.
"""

import base64
import re
import uuid
from datetime import UTC, datetime, timedelta

from fastapi import APIRouter, HTTPException
from psycopg.types.json import Jsonb

from . import db
from .place import NEAR, guess

KIND, TABLE, KEPT = "ble.seen", "ble_rows", timedelta(days=1)
router = APIRouter(prefix="/api/ble")


class Late(ValueError):
    """Older than the day on arrival. Expected after a phone was away, so the owner isn't told about it."""


def check(body: dict, at: datetime) -> None:
    """Refuse what doesn't fit, before it reaches the table."""
    if at <= datetime.now(UTC) - KEPT:
        raise Late("Bluetooth is kept for 1 day, and this record is older")
    if not re.fullmatch(r"[\w:.-]{1,64}", str(body.get("address") or "")):
        raise ValueError("address is missing or wrong")
    for name, form in (("fields", dict), ("unknown", list), ("raw", str)):
        if body.get(name) is not None and not isinstance(body[name], form):
            raise ValueError(f"{name} has the wrong type")
    try:
        base64.b64decode(body.get("raw") or "", validate=True)
    except ValueError as e:
        raise ValueError("raw is not base64") from e


async def keep(c, r: dict) -> bool:
    """Not cleaned like other records: decoded names and bytes would be mistaken for secrets, and all of it goes within a day."""
    b = r["body"]
    dbm = b.get("dbm")
    dbm = round(dbm) if isinstance(dbm, int | float) and not isinstance(dbm, bool) and -200 < dbm < 100 else None
    done = await c.execute(
        "INSERT INTO ble_rows (id,device,at,address,dbm,lat,lon,rounded_m,body) VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s) ON CONFLICT DO NOTHING",
        (r["id"], r["device"], r["at"], str(b["address"]).upper(), dbm, r["lat"], r["lon"], r["rounded_m"], Jsonb(b)))
    return bool(done.rowcount)


async def forget() -> str:
    n = await db.run("DELETE FROM ble_rows WHERE at <= now() - interval '1 day'")
    return f"{n} records deleted"


async def kept() -> dict:
    """Its line on the cleaning page."""
    r = await db.row("SELECT count(*) AS n, min(at) AS oldest FROM ble")
    return {"name": "Bluetooth", "days": 1, "default": 1, "fixed": True, "records": r["n"], "oldest": r["oldest"]}


async def places(addresses: list[str]) -> dict[str, dict]:
    """Where each device probably was, from the readings of all phones. Only the strongest reading of each square goes to
    guess(), which uses the same squares, so the answer is the same and a busy day stays quick."""
    found = await db.rows(
        """SELECT DISTINCT ON (address, rough, a, b) address, rounded_m, coalesce(rounded_m,0)>0 AS rough, lat, lon, dbm,
             floor(lat*111320/%s) AS a, floor(lon*111320*cos(radians(lat))/%s) AS b
           FROM ble WHERE address=ANY(%s) AND lat IS NOT NULL AND dbm > -140 AND dbm < 0 ORDER BY address, rough, a, b, dbm DESC, at""",
        NEAR["grid"], NEAR["grid"], addresses)
    heard: dict[str, dict] = {}
    for r in found:
        heard.setdefault(r["address"], {}).setdefault(r["rough"], []).append(r)
    out = {}
    for address, of in heard.items():
        rows = of.get(False) or of[True]  # a place the phone rounded counts only when there is no exact one
        g = guess(((r["lat"], r["lon"], r["dbm"]) for r in rows), **NEAR)
        out[address] = {**g, "off": max(g["off"], *(r["rounded_m"] or 0 for r in rows)), "rounded": False not in of}
    return out


@router.get("")
async def devices(device: str | None = None):
    last = lambda k: f"(array_agg(body->>'{k}' ORDER BY at DESC) FILTER (WHERE body->>'{k}' <> ''))[1] AS {k}"  # noqa: E731
    found = await db.rows(
        f"""SELECT address, (array_agg(id ORDER BY at DESC))[1] AS id, count(*) AS n, min(at) AS first, max(at) AS last, max(dbm) AS best,
              (array_agg(dbm ORDER BY at DESC))[1] AS dbm, (array_agg(body->'tx' ORDER BY at DESC))[1] AS tx,
              (array_agg(coalesce(body->>'own','')='true' ORDER BY at DESC))[1] AS own, {last('name')}, {last('type')}, {last('tag')}, {last('company')},
              count(*) OVER () AS total
            FROM ble {'WHERE device=%s' if device else ''} GROUP BY address ORDER BY last DESC LIMIT 2000""", *([device] if device else []))
    at, total = await places([r["address"] for r in found]), found[0]["total"] if found else 0
    return {"total": total, "devices": [{k: v for k, v in r.items() if k != "total"} | {"place": at.get(r["address"])} for r in found]}


@router.get("/{ident}")
async def one(ident: uuid.UUID):
    """One device's day. Asked for by the id of any of its records, so that no address ends up in a log of visited pages."""
    a = await db.row("SELECT address FROM ble WHERE id=%s", ident)
    if not a:
        raise HTTPException(404, "Not kept any more")
    return {
        "address": a["address"],
        "signal": await db.rows(
            """SELECT date_trunc('minute', at) AS at, device, max(dbm) AS dbm, (array_agg(lat ORDER BY dbm DESC NULLS LAST))[1] AS lat,
                 (array_agg(lon ORDER BY dbm DESC NULLS LAST))[1] AS lon FROM ble WHERE address=%s GROUP BY 1,2 ORDER BY 1""", a["address"]),
        # A record counts as a change when its bytes or decoded parts differ from those of the record before it.
        "changes": await db.rows(
            """SELECT id, at, device, body, count(*) OVER () AS of FROM (SELECT *, row_number() OVER w AS i, lag(body) OVER w AS was FROM ble
                 WHERE address=%s WINDOW w AS (ORDER BY at, id)) x
               WHERE i=1 OR body->'raw' IS DISTINCT FROM was->'raw' OR body->'fields' IS DISTINCT FROM was->'fields'
                 OR body->'unknown' IS DISTINCT FROM was->'unknown' ORDER BY at DESC, id DESC LIMIT 200""", a["address"])}
