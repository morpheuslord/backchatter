"""One satellite, tower, Wi-Fi access point or connection over time: when it was there, how strongly, and where the phone was."""

import re
import uuid
from datetime import datetime
from typing import Literal

from fastapi import APIRouter, HTTPException, Query
from psycopg.types.json import Jsonb

from . import db

router = APIRouter(prefix="/api/track")
MOST = 600  # points in one answer
SPELLS = 400
# The same identity as on the page of each kind.
CELL = "concat_ws('-', body->>'mcc', body->>'mnc', body->>'tac', body->>'cid')"
UNIT = {"sat": "dB-Hz", "cell": "dBm", "wifi": "dBm", "flow": "bytes", "server": "bytes"}


def number(k: str) -> str:
    """A field that should be a number. Whatever else a phone sent there counts as missing."""
    return f"CASE WHEN jsonb_typeof(body->'{k}')='number' OR body->>'{k}' ~ '^-?[0-9]+$' THEN (body->>'{k}')::float END"


async def source(what: str, ident: str) -> tuple[str, str, str, list]:
    """Which records are its readings, the value of one, what else belongs to one, and the arguments of the first."""
    if what == "sat":
        m = re.fullmatch(r"([A-Za-z]{2,12})-(\d{1,6})", ident)
        if not m:
            raise HTTPException(404, "No such satellite")
        # A phone lists a satellite once per frequency. One moment becomes one reading with the strongest, and `all` keeps each.
        # The name goes in as text, because a path with variables takes three times as long. It holds only letters and digits.
        signals = f"jsonb_path_query(body, '$.sats[*] ? (@.svid == {int(m[2])} && @.system == \"{m[1]}\" && @.cn0 > 0)')"
        return ("kind='sat.seen' AND body @> %s", f"(SELECT max((x->>'cn0')::float) FROM {signals} x)",
                f"""(SELECT (array_agg(x ORDER BY (x->>'cn0')::float DESC))[1] || jsonb_build_object('used', bool_or(x->>'used'='true'),
                      'all', jsonb_agg(x->'cn0' ORDER BY (x->>'cn0')::float DESC)) FROM {signals} x)""",
                [Jsonb({"sats": [{"system": m[1], "svid": int(m[2])}]})])
    if what in ("cell", "wifi"):
        kind, same, k = ("tower.seen", CELL, "radio") if what == "cell" else ("wifi.seen", "body->>'bssid'", "channel")
        return f"kind='{kind}' AND {same}=%s", number("dbm"), f"jsonb_build_object('{k}', body->'{k}')", [ident]
    out, in_ = number("out"), number("in")
    both = f"CASE WHEN {out} IS NOT NULL OR {in_} IS NOT NULL THEN coalesce({out},0)+coalesce({in_},0) END"
    more = f"jsonb_build_object('app', app, 'out', {out}, 'in', {in_}, 'ms', {number('ms')})"
    if what == "server":
        return "kind='flow' AND host=%s", both, more, [ident.lower()]
    try:
        f = await db.row("SELECT app, host, body->>'ip' AS ip FROM records WHERE id=%s AND kind='flow'", uuid.UUID(ident))
    except ValueError:
        f = None
    if not f:
        raise HTTPException(404, "This connection is not stored any more")
    if f["host"]:
        return "kind='flow' AND app=%s AND host=%s", both, more, [f["app"], f["host"]]
    return "kind='flow' AND app=%s AND host IS NULL AND body->>'ip' IS NOT DISTINCT FROM %s", both, more, [f["app"], f["ip"]]


@router.get("/{what}/{ident}")
async def track(what: Literal["sat", "cell", "wifi", "flow", "server"], ident: str, device: str | None = None,
                since: datetime | None = Query(None, alias="from"), until: datetime | None = Query(None, alias="to")):
    """`first`, `last` and `readings` are about everything stored. `spells` and `points` are those between `from` and `to`.

    A spell ends when the next reading is further away than usual: four times the usual distance, at least 30 seconds and at most an hour.
    Of too many points the lowest and the highest of each slice of time stay, so no peak or dip is lost."""
    which, value, more, args = await source(what, ident)
    if device:
        which, args = which + " AND device=%s", [*args, device]
    r = (await db.row(
        f"""WITH r AS MATERIALIZED (SELECT id, at, device, v FROM (SELECT id, at, device, {value} AS v FROM records WHERE {which} OFFSET 0) x
            {'' if what in ('flow', 'server') else 'WHERE v IS NOT NULL'}),
          g AS (SELECT *, extract(epoch FROM at - lag(at) OVER (PARTITION BY device ORDER BY at, id))::float AS since FROM r),
          s AS (SELECT count(*) AS n, min(at) AS first, max(at) AS last,
                  coalesce(least(greatest(4 * percentile_disc(0.5) WITHIN GROUP (ORDER BY since), 30), 3600), 3600) AS gap FROM g),
          a AS MATERIALIZED (SELECT g.*, count(*) FILTER (WHERE since IS NULL OR since > gap) OVER (PARTITION BY device ORDER BY at, id) AS spell FROM g, s),
          w AS MATERIALIZED (SELECT * FROM a WHERE at >= coalesce(%s, at) AND at <= coalesce(%s, at)),
          ws AS (SELECT count(*) AS n, count(DISTINCT device) AS phones, min(at) AS lo, max(at) AS hi FROM w),
          l AS (SELECT device, spell, min(at) AS "from", max(at) AS "to", count(*) AS n, min(v) AS low, max(v) AS high FROM a GROUP BY 1,2),
          ls AS (SELECT * FROM l WHERE "to" >= coalesce(%s, "to") AND "from" <= coalesce(%s, "from")),
          b AS (SELECT w.*, ws.hi, ws.n, floor(extract(epoch FROM at - ws.lo) / greatest(extract(epoch FROM ws.hi - ws.lo), 1) * ({MOST // 2 - 2} / ws.phones)) AS slice FROM w, ws),
          p AS (SELECT *, row_number() OVER (PARTITION BY device, slice ORDER BY v, at) AS low, row_number() OVER (PARTITION BY device, slice ORDER BY v DESC NULLS LAST, at) AS high FROM b)
        SELECT json_build_object('readings', s.n, 'first', s.first, 'last', s.last, 'gap_s', s.gap, 'between', ws.n, 'spells_total', (SELECT count(*) FROM ls),
          'spells', (SELECT json_agg(x ORDER BY x."from" DESC) FROM (SELECT * FROM ls ORDER BY "from" DESC LIMIT {SPELLS}) x),
          'points', (SELECT json_agg(json_build_object('id', id, 'at', at, 'device', device, 'v', val, 'spell', spell, 'lat', lat, 'lon', lon, 'rounded_m', rounded_m, 'more', {more}) ORDER BY at, id)
                     FROM (SELECT id, v AS val, spell FROM p WHERE n <= {MOST} OR low=1 OR high=1 OR at=hi) q JOIN records USING (id))) AS of FROM s, ws""", *args, since, until, since, until))["of"]
    points = r["points"] or []
    return r | {"what": what, "id": ident, "unit": UNIT[what], "spells": r["spells"] or [],
                "points": [p | p.pop("more") for p in points], "thinned": len(points) < r["between"]}
