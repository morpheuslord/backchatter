"""Where towers, Wi-Fi access points and Bluetooth devices probably stand, from the readings of all phones together.

Postgres keeps the strongest reading of each square, guess() and walk() in place.py do the rest. They use the same squares, so the
answer is that of all readings. What it can't know is said instead: one spot has no direction, and something that is strong at
spots far apart travels with somebody.
"""

import asyncio
import json
import uuid

from fastapi import APIRouter, HTTPException

from . import db
from .place import NEAR, TOWER, WALK, guess, metres, square, walk

router = APIRouter(prefix="/api/places")
DBM = "CASE WHEN body->>'dbm' ~ '^-?[0-9]{1,3}$' THEN (body->>'dbm')::int END"
TA = "CASE WHEN body->>'ta' ~ '^[0-9]{1,4}$' THEN (body->>'ta')::int END"
CELL = "concat_ws('-', body->>'mcc', body->>'mnc', body->>'tac', body->>'cid')"
# What to read, what tells one transmitter from another, the limits for guess() or walk(), and the strongest a phone could hear it at one
# metre in the open. Removed hardware addresses are all the same word, so they are nobody's.
KINDS = {
    "tower": {"of": "records WHERE kind='tower.seen'", "key": CELL, "dbm": DBM, "how": TOWER, "one_metre": None},
    "wifi": {"of": "records WHERE kind='wifi.seen' AND body->>'bssid' <> '[device]'", "key": "body->>'bssid'", "dbm": DBM, "how": WALK, "one_metre": -30},
    "ble": {"of": "ble WHERE true", "key": "address", "dbm": "dbm", "how": NEAR, "one_metre": -40},
}
# The newest channel and band of a network, which turn its strength into metres. Without a band the channel tells it.
RADIO = """(max(ARRAY[extract(epoch FROM at)::float8, CASE WHEN body->>'channel' ~ '^[0-9]{1,3}$' THEN (body->>'channel')::float8 ELSE 0 END,
  CASE body->>'band' WHEN '2.4 GHz' THEN 2 WHEN '5 GHz' THEN 5 WHEN '6 GHz' THEN 6 ELSE 0 END]))[2:3]::int[]"""
BANDS = {2: "2.4 GHz", 5: "5 GHz", 6: "6 GHz"}
SLACK = 150  # metres two places may be wrong together, also when they were noted from a moving car
# Seconds in Redis after the last look, where an answer counts only while it still fits what is stored. Bluetooth goes within a
# minute, as in the table itself.
KEPT = {"tower": 900, "wifi": 900, "ble": 60}
# The distance one step of timing advance stands for, as in taMetres() in the app
STEP = {"LTE": 78.125, "4G": 78.125, "GSM": 553.5, "2G": 553.5}


def reach(dbm: float, one_metre: float) -> float:
    """The farthest a transmitter can be when it is heard this strongly, with nothing in between. Walls only make it nearer."""
    return 10 ** ((one_metre - dbm) / 20)


def travels(spots: list[tuple], one_metre: float) -> float | None:
    """How far apart spots are that can't both have heard it in one place. The 50 strongest against all find it, and stay quick."""
    for a in sorted(spots, key=lambda s: -s[2])[:50]:
        near = SLACK + a[3] + reach(a[2], one_metre)
        # Metres are never more than these degrees, which are quick to tell for the many spots close by.
        far = [d for b in spots if (abs(a[0] - b[0]) + abs(a[1] - b[1])) * 111320 > near
               and (d := metres(a[0], a[1], b[0], b[1])) > near + b[3] + reach(b[2], one_metre)]
        if far:
            return max(far)
    return None


def work_out(kind: str, heard: list[tuple], radio: list[int] | None = None) -> dict:
    """heard: (lat, lon, dBm, rounded_m, device, first, last), the strongest of each square and phone. `lat` and `lon` are missing
    while nothing can be said, and `placed` is false while only the spot it was heard from is known.
    `why` is there when a walk was not enough: see walk(). radio: [channel, band] of a network."""
    how, one_metre = KINDS[kind]["how"], KINDS[kind]["one_metre"]
    heard.sort(key=lambda h: h[5])  # of two equally strong the earlier counts
    used = [h for h in heard if not h[3]]
    why = ""
    if kind == "wifi":
        g, why = walk((h[:3] for h in used), BANDS.get(radio[1]), radio[0], **how) if used else (None, "few")
        used = used or heard
        g = g or guess((h[:3] for h in used), **NEAR)  # where it was heard, for what can't be placed
    else:
        g = guess((h[:3] for h in used), **how)
    if not g:  # places the phone rounded count only when the exact ones don't say enough
        used, g = heard, guess((h[:3] for h in heard), **how)
    rough = max(h[3] for h in used)
    out = {"places": len({square(h[0], h[1], how["grid"]) for h in used}), "phones": len({h[4] for h in used}), "rounded": rough > 0, "placed": False}
    if not g:
        return out
    out |= {"lat": g["lat"], "lon": g["lon"], "off": max(g["off"], rough), "placed": True}
    if one_metre is not None:
        best = max(used, key=lambda h: h[2])
        # Three squares side by side are still one spot. Then only the strongest spot is told, not a middle where nothing was heard.
        out["placed"] = not rough and (not why if kind == "wifi" else g["places"] >= 3 and any(metres(best[0], best[1], h[0], h[1]) >= 25 for h in used))
        if not out["placed"] and not rough:
            out |= {"lat": best[0], "lon": best[1]} | ({"why": why} if why in ("line", "agree") else {})
        if apart := travels(used, one_metre):
            at = max(used, key=lambda h: h[6])
            out.pop("why", None)
            out |= {"lat": at[0], "lon": at[1], "off": max(NEAR["floor"], rough), "placed": False, "moves": round(apart)}
    return out


async def squares(kind: str, device: str | None, keys: list[str] | None = None) -> dict[str, list[tuple]]:
    k, grid = KINDS[kind], KINDS[kind]["how"]["grid"]
    # The largest of these lists is the strongest reading, and of equals the earliest. That needs no sorting.
    found = await db.rows(
        f"""SELECT key, device, rounded, max(ARRAY[dbm, -extract(epoch FROM at)::float8, lat, lon]) AS top, max(extract(epoch FROM at)::float8) AS last
            FROM (SELECT {k['key']} AS key, device, coalesce(rounded_m,0) AS rounded, {k['dbm']} AS dbm, at, lat, lon FROM {k['of']} AND lat IS NOT NULL
                  {'AND device=%s' if device else ''} {f"AND {k['key']}=ANY(%s)" if keys is not None else ''}) x
            WHERE key <> '' AND dbm > -140 AND dbm < 0
            GROUP BY key, device, rounded, floor(lat*111320/{grid}), floor(lon*111320*cos(radians(lat))/{grid})""",
        *([device] if device else []), *([keys] if keys is not None else []))
    out: dict[str, list[tuple]] = {}
    for r in found:
        dbm, at, lat, lon = r["top"]
        out.setdefault(r["key"], []).append((lat, lon, round(dbm), r["rounded"], r["device"], -at, r["last"]))
    return out


async def places(kind: str, device: str | None = None, keys: list[str] | None = None) -> dict[str, dict]:
    """The place of each transmitter. Only those whose readings changed are worked out again, whether some came, went or were rounded."""
    k, name = KINDS[kind], f"places:{kind}:{device or ''}"
    wifi = kind == "wifi"  # its channel counts also from a reading without a place, as on the phone
    found = await db.rows(
        f"""SELECT key, count(*) || ' ' || sum(uuid_hash(id)::bigint) || ' ' || sum(rounded) AS mark {f", {RADIO} AS radio" if wifi else ""}
            FROM (SELECT {k['key']} AS key, id, coalesce(rounded_m,0) AS rounded {", at, body" if wifi else ""} FROM {k['of']}
                  {"" if wifi else "AND lat IS NOT NULL"} {'AND device=%s' if device else ''}) x
            WHERE key <> '' {'AND key=ANY(%s)' if keys is not None else ''} GROUP BY key""",
        *([device] if device else []), *([keys] if keys is not None else []))
    radio = {r["key"]: r.get("radio") for r in found}
    marks = {r["key"]: f"{r['mark']} {radio[r['key']]}" for r in found}
    had = {key.decode(): json.loads(v) for key, v in (await db.redis.hgetall(name)).items()}
    out = {key: had[key][1] for key, mark in marks.items() if key in had and had[key][0] == mark}
    todo = [key for key in marks if key not in out]
    if todo:
        heard = await squares(kind, device, todo if out or keys is not None else None)
        new = await asyncio.to_thread(lambda: {key: work_out(kind, h, radio[key]) for key, h in heard.items() if key in radio})
        new = {key: new.get(key) for key in todo}  # None when no reading told its strength
        await db.redis.hset(name, mapping={key: json.dumps([marks[key], v]) for key, v in new.items()})
        out |= new
    if gone := had.keys() - marks.keys():
        await db.redis.hdel(name, *gone)
    await db.redis.expire(name, KEPT[kind])
    return {key: v for key, v in out.items() if v}


@router.get("/{kind}/{ident}")
async def spots(kind: str, ident: uuid.UUID, device: str | None = None):
    """Where one transmitter was heard, the strongest spots first. Asked for by the id of one of its records, like a Bluetooth device."""
    if kind not in KINDS:
        raise HTTPException(404, "There is no such kind")
    k, a = KINDS[kind], [device] if device else []
    one = await db.row(f"SELECT {k['key']} AS key FROM {k['of']} AND id=%s", ident)
    if not one:
        raise HTTPException(404, "Not kept any more")
    heard = sorted((await squares(kind, device, [one["key"]])).get(one["key"], []), key=lambda h: -h[2])
    rings = [] if kind != "tower" else await db.rows(
        f"""SELECT DISTINCT ON (round(lat::numeric,3), round(lon::numeric,3)) at, lat, lon, {TA} AS ta, upper(body->>'radio') AS radio FROM {k['of']}
            AND {CELL}=%s AND {TA} IS NOT NULL AND coalesce(rounded_m,0)=0 AND lat IS NOT NULL {'AND device=%s' if device else ''}
            ORDER BY round(lat::numeric,3), round(lon::numeric,3), at DESC""", one["key"], *a)
    return {"of": len(heard), "spots": [{"lat": h[0], "lon": h[1], "dbm": h[2], "rounded_m": h[3], "device": h[4]} for h in heard[:2000]],
            # Each timing advance is a measured distance, so the tower stands somewhere on the ring.
            "rings": [{"at": r["at"], "lat": r["lat"], "lon": r["lon"], "metres": r["ta"] * STEP[r["radio"]], "within": STEP[r["radio"]]}
                      for r in sorted(rings, key=lambda r: r["at"], reverse=True) if r["radio"] in STEP][:8]}
