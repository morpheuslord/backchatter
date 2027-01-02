"""The phone's own connections: each time it was joined to a Wi-Fi network, each day of mobile data, and what went over them.

A flow belongs to a connection only because the phone said so in `link`. Nothing here is worked out from times or names.
"""

import re
import time
import uuid
from datetime import UTC, date, datetime, timedelta

import psycopg
from fastapi import APIRouter, HTTPException

from . import db

KIND = "wifi.link"
MOBILE = "mobile"
router = APIRouter(prefix="/api/wifi/links")
SPACE = uuid.UUID("6f1d8a52-3c0e-4b7a-9d55-0b6c2f4e7a10")
ROW = re.compile(r"(?:wifi:)?(\d{1,18})")
QUIET = 5 * 60_000  # the phone reads the signal every 10 seconds, so after this long it may have left without being able to say so


# What arrives ----------------------------------------------------------------


def name(v, device: str) -> str | None:
    """The one id for a connection. The app may number its own, as `wifi:12` for the record and `12` in a flow. Together with the
    device that number is as good as an id, so both get the same one here, whichever arrives first."""
    if isinstance(v, bool) or not isinstance(v, str | int):
        return None
    if v == MOBILE:
        return MOBILE
    if m := ROW.fullmatch(str(v)):
        return str(uuid.uuid5(SPACE, f"{device}/wifi:{int(m[1])}"))
    try:
        return str(uuid.UUID(str(v)))
    except ValueError:
        return None


def _time(v) -> bool:
    return isinstance(v, int | float) and not isinstance(v, bool) and 1_420_070_400_000 <= v <= (time.time() + 86400) * 1000


def check(body: dict) -> None:
    for k, form in (("ssid", str), ("bssid", str), ("security", str), ("why", str), ("signal", list)):
        if body.get(k) is not None and not isinstance(body[k], form):
            raise ValueError(f"{k} has the wrong type")
    for k in ("joined", "left"):
        if body.get(k) in (None, 0):  # not left yet
            body.pop(k, None)
        elif not _time(body[k]):
            raise ValueError(f"{k} is not a time")
    body["signal"] = sorted(s for s in body.get("signal") or [] if isinstance(s, list) and len(s) == 2 and _time(s[0])
                            and isinstance(s[1], int | float) and -200 < s[1] < 100)


# What the page asks for --------------------------------------------------------

# Exactly as in the index of 008_links.sql. What isn't the id of a connection counts as none given.
LINK = "CASE WHEN body->>'link' ~ '^(mobile|[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12})$' THEN body->>'link' ELSE '' END"
NUM = lambda k: f"coalesce({db.number(k)},0)"  # noqa: E731
TILL = f"at + make_interval(secs => least({NUM('ms')}, 2.6e9) / 1000)"
SUMS = f"""count(*) AS n, count(*) FILTER (WHERE body->>'blocked'='true') AS blocked, coalesce(sum({NUM('out')}),0) AS out,
           coalesce(sum({NUM('in')}),0) AS "in", min(at) AS first, max(at) AS last"""
OF = f"kind='flow' AND {LINK}=%s AND device=%s AND at>=%s AND at<%s"
EVER = datetime(2000, 1, 1, tzinfo=UTC), datetime(2200, 1, 1, tzinfo=UTC)
HEAD = f"""SELECT r.id, r.device, r.at, r.lat, r.lon, r.rounded_m, r.body-'signal' AS body, r.body->'signal'->-1 AS signal,
  NOT r.body ? 'left' AND EXISTS (SELECT 1 FROM records n WHERE n.kind='{KIND}' AND n.device=r.device AND n.at>r.at) AS passed FROM records r"""


def wifi(r: dict) -> dict:
    """One Wi-Fi connection. `state` is `left`, `on`, or `quiet` when the phone never said that it left but isn't known to be on it either."""
    b, passed = r.pop("body"), r.pop("passed")
    word = r["signal"][0] if r["signal"] else r["at"].timestamp() * 1000
    return {**b, **r, "key": str(r["id"]), "what": "wifi", "link": str(r["id"]), "span": EVER, "heard": round(word),
            "state": "left" if "left" in b else "quiet" if passed or time.time() * 1000 - word > QUIET else "on"}


async def days(device: str | None, until: datetime, zone: str, most: int) -> list[dict]:
    """The newest days with mobile data, and those with flows the phone gave no connection for. Steps from day to day through the
    index, so it doesn't matter how many flows a day has."""
    newest = f"SELECT at FROM records r WHERE kind='flow' AND {LINK}=d.link AND r.device=d.device AND at"
    found = await db.rows(
        f"""WITH RECURSIVE d AS (
              SELECT d.device, d.link, ({newest}<=%(until)s ORDER BY at DESC LIMIT 1) AS at, 1 AS i
              FROM (SELECT x.id AS device, k.link FROM devices x, (VALUES ('{MOBILE}'), ('')) k(link) WHERE %(device)s::text IS NULL OR x.id=%(device)s) d
              UNION ALL
              SELECT d.device, d.link, ({newest}<date_trunc('day', d.at, %(zone)s::text) ORDER BY at DESC LIMIT 1), i+1 FROM d WHERE d.at IS NOT NULL AND i<%(most)s),
            e AS (SELECT device, link, date_trunc('day', at, %(zone)s::text) AS start, to_char(at AT TIME ZONE %(zone)s::text, 'YYYY-MM-DD') AS day,
                    (date_trunc('day', at AT TIME ZONE %(zone)s::text) + interval '1 day') AT TIME ZONE %(zone)s::text AS stop FROM d WHERE at IS NOT NULL)
            SELECT d.*, ({newest}<d.stop ORDER BY at DESC LIMIT 1) AS at FROM e d""",
        until=until, device=device, zone=zone, most=most)
    return [{"key": f"{r['link'] or 'none'}_{r['device']}_{r['day']}", "what": r["link"] or "none", "device": r["device"], "link": r["link"], "day": r["day"],
             "at": r["at"], "span": (r["start"], r["stop"])} for r in found]


async def unsent(device: str | None) -> list[dict]:
    """Connections that flows name, but whose own record never came."""
    found = await db.rows(
        f"""WITH RECURSIVE d AS (
              (SELECT {LINK} AS link, device, at FROM records WHERE kind='flow' AND {LINK}>'' ORDER BY {LINK}, device, at DESC LIMIT 1)
              UNION ALL
              SELECT x.* FROM d, LATERAL (SELECT {LINK} AS link, r.device, r.at FROM records r WHERE kind='flow' AND {LINK}>d.link
                ORDER BY {LINK}, device, at DESC LIMIT 1) x)
            SELECT * FROM d WHERE link<>'{MOBILE}' AND (%(device)s::text IS NULL OR device=%(device)s)
              AND NOT EXISTS (SELECT 1 FROM records r WHERE r.id=CASE WHEN d.link<>'{MOBILE}' THEN d.link::uuid END AND r.kind='{KIND}')""",
        device=device)
    return [{"key": f"unsent_{r['device']}_{r['link']}", "what": "unsent", "device": r["device"], "link": r["link"], "at": r["at"], "span": EVER} for r in found]


def out(e: dict) -> dict:
    return {k: v for k, v in e.items() if k not in ("span", "link")}


@router.get("")
async def links(device: str | None = None, zone: str = "UTC", before: str | None = None, limit: int = 30):
    """Newest first, whatever kind they are. The day of mobile data counts as its last flow. What is going on now leads the first page."""
    limit = min(max(limit, 1), 100)
    try:
        ms, _, last = before.partition("_") if before else (str(EVER[1].timestamp() * 1e6), "", "~")
        until = datetime.fromtimestamp(float(ms) / 1e6, UTC)
    except (ValueError, OverflowError) as e:
        raise HTTPException(400, "Wrong page marker") from e
    w, a = ("AND r.device=%s", [device]) if device else ("", [])
    most = limit + 2
    found = [wifi(r) for r in await db.rows(f"{HEAD} WHERE r.kind='{KIND}' AND r.at<=%s {w} ORDER BY r.at DESC, r.id DESC LIMIT %s", until, *a, most)]
    try:
        found += await days(device, until, zone, most)
    except psycopg.errors.InvalidParameterValue as e:
        raise HTTPException(400, "This server does not know your time zone") from e
    found += await unsent(device)
    place = lambda e: (e["at"], e["key"])  # noqa: E731
    found = sorted((e for e in found if place(e) < (until, last)), key=place, reverse=True)
    page = found[:limit]
    sums = await db.rows(
        f"""SELECT s.* FROM unnest(%s::text[], %s::text[], %s::timestamptz[], %s::timestamptz[]) WITH ORDINALITY e(link, device, a, b, i),
              LATERAL (SELECT {SUMS} FROM records r WHERE kind='flow' AND {LINK}=e.link AND r.device=e.device AND at>=e.a AND at<e.b) s ORDER BY e.i""",
        [e["link"] for e in page], [e["device"] for e in page], [e["span"][0] for e in page], [e["span"][1] for e in page]) if page else []
    items = [out(e) | {"sums": s} for e, s in zip(page, sums, strict=True)]
    end = page[-1] if len(found) > limit else None
    return {"links": items if before else sorted(items, key=lambda e: e.get("state") != "on"),
            "next": f"{round(end['at'].timestamp() * 1e6)}_{end['key']}" if end else None}


async def find(key: str, zone: str) -> dict:
    what, _, rest = key.partition("_")
    device, _, ref = rest.rpartition("_")
    try:
        if not rest:
            r = await db.row(f"{HEAD} WHERE r.id=%s AND r.kind='{KIND}'", uuid.UUID(key))
            if r:
                return wifi(r)
        elif what == "unsent":
            return {"key": key, "what": what, "device": device, "link": str(uuid.UUID(ref)), "span": EVER}
        elif what in (MOBILE, "none"):
            d = date.fromisoformat(ref)
            r = await db.row("SELECT %s::timestamp AT TIME ZONE %s::text AS a, %s::timestamp AT TIME ZONE %s::text AS b", d, zone, d + timedelta(days=1), zone)
            return {"key": key, "what": what, "device": device, "link": MOBILE if what == MOBILE else "", "day": ref, "span": (r["a"], r["b"])}
    except (ValueError, OverflowError, psycopg.errors.InvalidParameterValue) as e:
        raise HTTPException(400, "Wrong name for a connection") from e
    raise HTTPException(404, "Nothing is stored about this connection")


async def requests(of: list, device: str) -> list[dict]:
    """Decrypted requests carry no connection of their own. One counts when the same app had a flow to the same server here at that
    very moment, and none over another connection."""
    span = await db.row(f"SELECT min(at) AS a, max({TILL}) AS b FROM records WHERE {OF}", *of)
    if not span["a"] or not await db.row("SELECT 1 AS x FROM records WHERE kind='http' AND device=%s AND at BETWEEN %s AND %s LIMIT 1", device, span["a"], span["b"]):
        return []
    return await db.rows(
        f"""WITH l AS MATERIALIZED (SELECT app, host, at, {TILL} AS till FROM records WHERE {OF} AND host IS NOT NULL),
              h AS MATERIALIZED (SELECT id, app, host, at FROM records WHERE kind='http' AND device=%s AND at BETWEEN %s AND %s),
              o AS MATERIALIZED (SELECT app, host, at, {TILL} AS till FROM records WHERE kind='flow' AND device=%s AND at BETWEEN %s::timestamptz-interval '1 day' AND %s
                AND (app,host) IN (SELECT app, host FROM h) AND {LINK}<>%s)
            SELECT app, host, count(*) AS n, max(at) AS last, (array_agg(id ORDER BY at DESC))[1] AS id FROM h
            WHERE EXISTS (SELECT 1 FROM l WHERE l.app=h.app AND l.host=h.host AND h.at BETWEEN l.at AND l.till)
              AND NOT EXISTS (SELECT 1 FROM o WHERE o.app=h.app AND o.host=h.host AND h.at BETWEEN o.at AND o.till)
            GROUP BY 1,2 ORDER BY 3 DESC LIMIT 200""", *of, device, span["a"], span["b"], device, span["a"], span["b"], of[0])


@router.get("/{key}")
async def one(key: str, zone: str = "UTC"):
    """One connection and what was exchanged over it. Its contents stay where they are, in the records of the requests."""
    e = await find(key, zone)
    of = [e["link"], e["device"], *e["span"]]
    sums = await db.row(f"SELECT {SUMS} FROM records WHERE {OF}", *of)
    signal = await db.row("SELECT body->'signal' AS v FROM records WHERE id=%s", e["id"]) if e["what"] == "wifi" else None
    return {**out(e), "sums": sums, "readings": (signal and signal["v"]) or [],
            "apps": await db.rows(f"SELECT app, {SUMS}, count(DISTINCT coalesce(host, body->>'ip')) AS servers FROM records WHERE {OF} GROUP BY 1 ORDER BY n DESC, app LIMIT 200", *of),
            "servers": await db.rows(f"SELECT host, CASE WHEN host IS NULL THEN body->>'ip' END AS ip, {SUMS}, count(DISTINCT app) AS apps, max(body->>'tracker') FILTER (WHERE body->>'tracker' NOT IN ('false','')) AS tracker "
                                     f"FROM records WHERE {OF} GROUP BY 1,2 ORDER BY n DESC, 1 LIMIT 200", *of),
            "requests": await requests(of, e["device"])}


@router.get("/{key}/flows")
async def flows(key: str, zone: str = "UTC", blocked: bool = False, before: str | None = None):
    e = await find(key, zone)
    w, a = OF + (" AND body->>'blocked'='true'" if blocked else ""), [e["link"], e["device"], *e["span"]]
    if before:
        try:
            at, ident = before.split("_")
            a += [datetime.fromtimestamp(int(at) / 1e6, UTC), uuid.UUID(ident)]
        except (ValueError, OverflowError) as x:
            raise HTTPException(400, "Wrong page marker") from x
        w += " AND (at,id) < (%s,%s)"
    found = await db.rows(f"SELECT id, at, app, host, body FROM records WHERE {w} ORDER BY at DESC, id DESC LIMIT 51", *a)
    more = found[:50]
    return {"flows": more, "next": f"{round(more[-1]['at'].timestamp() * 1e6)}_{more[-1]['id']}" if len(found) > 50 else None}
