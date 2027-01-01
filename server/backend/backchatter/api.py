"""The service behind the web interface: reading, searching, investigations and settings."""

import asyncio
import base64
import hashlib
import json
import secrets
import shutil
import uuid
from contextlib import asynccontextmanager
from datetime import UTC, datetime, timedelta
from typing import Literal

from fastapi import Depends, FastAPI, HTTPException, Query, Request
from fastapi.responses import FileResponse, StreamingResponse
from psycopg.types.json import Jsonb
from pydantic import BaseModel, Field

from . import ai_api, auth, cleaning, config, crypto, db, export, keylog, radio, sites, sky, street
from .auth import contents_key, domain_only, proved, signed_in
from .cleaning import Cleaner


@asynccontextmanager
async def lifespan(app):
    async with db.lifespan():
        # Published for the pairing QR and for the browser, which encrypts AI keys with it.
        await db.set_setting("server_key", crypto.b64(crypto.public_raw(crypto.private_key("ingest.key"))))
        if not (await db.row("SELECT count(*) AS n FROM passkeys"))["n"]:
            print(f"\n  Open {config.ORIGIN}\n  Setup code: {await auth.setup_code()}\n", flush=True)
        yield


app = FastAPI(title="Backchatter", lifespan=lifespan, docs_url=None, redoc_url=None, openapi_url=None)
app.include_router(auth.router)
app.include_router(ai_api.router, dependencies=[Depends(signed_in)])
app.include_router(radio.router, dependencies=[Depends(signed_in)])
app.middleware("http")(auth.keep_cookie)
app.include_router(sky.router, dependencies=[Depends(signed_in)])
app.include_router(sites.router, dependencies=[Depends(signed_in)])
app.include_router(street.router, dependencies=[Depends(signed_in)])
In = Depends(signed_in)
KIND_OF = {k: name for name, (kinds, _) in cleaning.KEEP_GROUPS.items() for k in kinds}


@app.get("/api/health")
async def health():
    await db.row("SELECT 1 AS ok")
    await db.redis.ping()
    return {"ok": True}


def where(**f) -> tuple[str, list]:
    """Build a WHERE clause from the filters that are set."""
    parts, args = [], []
    for column, v in f.items():
        if v not in (None, ""):
            parts.append(column if "%s" in column else f"{column}=%s")
            args.append(v)
    return (" WHERE " + " AND ".join(parts) if parts else ""), args


def like(q: str | None) -> str | None:
    return "%" + q.lower().replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_") + "%" if q else None


# Overview ----------------------------------------------------------------------------


@app.get("/api/overview")
async def overview(device: str | None = None, b=In):
    w, a = where(device=device)
    days = await db.rows(
        f"""SELECT kind, (now()::date - at::date) AS ago, count(*) AS n, sum(bytes) AS bytes FROM records{w}
            {'AND' if w else 'WHERE'} at > now()::date - 89 GROUP BY 1,2""", *a)
    totals = await db.rows(f"SELECT kind, count(*) AS n, sum(bytes) AS bytes, min(at) AS first FROM records{w} GROUP BY 1", *a)
    keep, groups = await cleaning.periods(), {}
    for name in cleaning.KEEP_GROUPS:
        groups[name] = {"name": name, "days": [0] * 90, "records": 0, "bytes": 0, "keep": keep[name]}
    for d in days:
        if 0 <= d["ago"] < 90 and d["kind"] in KIND_OF:
            groups[KIND_OF[d["kind"]]]["days"][89 - d["ago"]] += d["n"]
    for t in totals:
        if t["kind"] in KIND_OF:
            g = groups[KIND_OF[t["kind"]]]
            g["records"] += t["n"]
            g["bytes"] += int(t["bytes"] or 0)
    wf, af = where(**{"f.device=%s": device})
    files = await db.row(f"SELECT coalesce(sum(size),0)::bigint AS n FROM files f{wf}", *af)
    disk = await asyncio.to_thread(shutil.disk_usage, config.DATA if config.DATA.exists() else "/")
    return {
        "since": min((t["first"] for t in totals), default=None), "groups": [g for g in groups.values() if g["records"]],
        "files": files["n"], "database": (await db.row("SELECT pg_database_size(current_database()) AS n"))["n"],
        "disk": {"total": disk.total, "free": disk.free}, "needs": await needs(device),
        "latest": await db.rows(
            f"""SELECT b.received AS at, b.stored, b.refused, b.route, d.name AS device FROM batches b
                JOIN devices d ON d.id=b.device {'WHERE b.device=%s' if device else ''}
                ORDER BY b.received DESC LIMIT 6""", *([device] if device else [])),
        "jobs": await db.rows("SELECT * FROM jobs ORDER BY last DESC NULLS LAST"),
    }


async def needs(device: str | None) -> list[dict]:
    """What waits for the owner."""
    out = []
    add = lambda icon, level, title, detail, page, ref="": out.append(  # noqa: E731
        {"icon": icon, "level": level, "title": title, "detail": detail, "page": page, "ref": str(ref)})
    dev, a = (" AND device=%s", [device]) if device else ("", [])
    for d in await db.rows("SELECT id,name FROM devices WHERE state='pending'"):
        add("smartphone", "wait", f"Confirm {d['name']}", "Compare the six digits on both screens", "devices", d["id"])
    for r in await db.rows("SELECT id,question,state FROM ai_runs WHERE state IN ('waiting','needs_you') ORDER BY at DESC LIMIT 3"):
        add("bot", "wait", "An analysis waits for you", r["question"], "analysis", r["id"])
    for f in await db.rows(f"SELECT id,title,detail,app FROM findings WHERE state='suggested'{dev} ORDER BY at DESC LIMIT 3", *a):
        add("bot", "wait", "Suggested finding to check", f["title"], "findings", f["id"])
    for r in await db.rows(
            f"""SELECT id,kind,body,at FROM records WHERE kind IN ('sat.alert','tower.alert','wifi.alert','alert')
                AND at > now() - interval '7 days'{dev} ORDER BY at DESC LIMIT 5""", *a):
        page = {"sat.alert": "satellites", "tower.alert": "towers", "wifi.alert": "wifi"}.get(r["kind"], "timeline")
        add("triangle-alert", "stop", r["body"].get("title") or r["kind"], r["body"].get("detail") or "", page, r["id"])
    x = await db.row(f"SELECT count(*) AS n, max(reason) AS why FROM refusals WHERE NOT seen{dev}", *a)
    if x["n"]:
        add("file-x", "wait", f"{x['n']} records were refused" if x["n"] > 1 else "1 record was refused", x["why"],
            "devices")
    for j in await db.rows("SELECT * FROM jobs WHERE ok=false"):
        add("triangle-alert", "stop", f"{j['name'].capitalize()} did not finish", j["note"] or "", "cleaning")
    return out


# Records --------------------------------------------------------------------------------

COLS = "id,device,kind,at,session,labels,lat,lon,rounded_m,app,host,body,sealed IS NOT NULL AS sealed,evidence,bytes"


@app.get("/api/records")
async def list_records(
    kind: str | None = None, device: str | None = None, app: str | None = None, host: str | None = None,
    session: uuid.UUID | None = None, since: datetime | None = None, until: datetime | None = None,
    q: str | None = None, method: str | None = None, status: str | None = None, tracker: bool | None = None,
    evidence: bool | None = None, before: str | None = None, oldest_first: bool = False,
    limit: int = Query(100, le=1000), b=In):
    w, a = where(**{
        "kind = ANY(%s)": kind.split(",") if kind else None, "device": device, "app": app, "host": host,
        "session": session, "at>=%s": since, "at<%s": until, "words LIKE %s": like(q), "evidence": evidence,
        "body->>'method'=%s": method, "left(body->>'status',1)=%s": status[:1] if status else None})
    if tracker is not None:
        w += (" AND " if w else " WHERE ") + ("" if tracker else "NOT ") + "coalesce(body->>'tracker','false') NOT IN ('false','')"
    if before:
        try:
            at, ident = before.split("_")
            a += [datetime.fromtimestamp(int(at) / 1e6, UTC), uuid.UUID(ident)]
        except ValueError as e:
            raise HTTPException(400, "Wrong page marker") from e
        w += (" AND " if w else " WHERE ") + f"(at,id) {'>' if oldest_first else '<'} (%s,%s)"
    order = "ASC" if oldest_first else "DESC"
    found = await db.rows(f"SELECT {COLS} FROM records{w} ORDER BY at {order}, id {order} LIMIT %s", *a, limit + 1)
    more = found[:limit]
    return {"records": more, "next": f"{int(more[-1]['at'].timestamp() * 1e6)}_{more[-1]['id']}"
            if len(found) > limit else None}


async def record(ident: uuid.UUID) -> dict:
    r = await db.row("SELECT * FROM records WHERE id=%s", ident)
    if not r:
        raise HTTPException(404, "Nothing is stored under this id")
    return r


async def open_contents(r: dict, key) -> dict | None:
    """Decrypt a request's contents, cleaning them again because the server could not do it on arrival."""
    if not r["sealed"] or key is None:
        return None
    try:
        plain = crypto.unseal(bytes(r["sealed"]), key,
                              crypto.info("contents", r["device"], str(r["id"]), round(r["at"].timestamp() * 1000)))
        v = json.loads(crypto.gunzip(plain))
    except (crypto.BadEnvelope, ValueError):
        return {"error": "These contents could not be decrypted"}
    cleaner = await Cleaner.load()
    await cleaner.prepare(v)
    return cleaner.value(v)


@app.get("/api/records/{ident}")
async def one_record(ident: uuid.UUID, request: Request, b=In):
    r = await record(ident)
    key = await contents_key(b, request)
    contents = await open_contents(r, key)
    files = await db.rows("SELECT f.sha,f.size,f.complete,f.parent,f.note,f.at FROM record_files x JOIN files f "
                          "ON f.sha=x.sha OR f.parent=x.sha WHERE x.record=%s ORDER BY f.at", ident)
    near = await db.rows(
        f"SELECT {COLS} FROM records WHERE device=%s AND id<>%s AND at BETWEEN %s AND %s AND kind IN "
        "('event','app.use','alert','app.change') ORDER BY at LIMIT 20",
        r["device"], ident, r["at"] - timedelta(minutes=2), r["at"] + timedelta(minutes=2))
    return {**r, "sealed": bool(r["sealed"]), "contents": contents, "locked": bool(r["sealed"]) and key is None,
            "files": files, "near": near,
            "findings": await db.rows("SELECT id,title,severity,state FROM findings WHERE %s = ANY(evidence)", ident)}


class Mark(BaseModel):
    evidence: bool


@app.patch("/api/records/{ident}")
async def mark_record(ident: uuid.UUID, m: Mark, b=In):
    await record(ident)
    await db.run("UPDATE records SET evidence=%s WHERE id=%s", m.evidence, ident)
    await db.audit(b["name"], "Marked as evidence" if m.evidence else "Released from evidence", record=str(ident))
    return {"ok": True}


@app.delete("/api/records/{ident}")
async def delete_record(ident: uuid.UUID, b=Depends(proved)):
    r = await record(ident)
    if r["evidence"]:
        raise HTTPException(409, "This is evidence. Release it first.")
    await db.run("DELETE FROM records WHERE id=%s", ident)
    await db.audit(b["name"], "Deleted a record", kind=r["kind"], record=str(ident))
    return {"ok": True}


@app.get("/api/files/{sha}")
async def download(sha: str, b=In):
    path = config.file_path(sha)
    f = path and await db.row("SELECT * FROM files WHERE sha=%s AND complete", sha)
    if not f:
        raise HTTPException(404, "This file has not arrived")
    await db.audit(b["name"], "Downloaded a file", sha=sha)
    return FileResponse(path, media_type="application/octet-stream", filename=f"{sha[:16]}.bin",
                        content_disposition_type="attachment")


@app.get("/api/search")
async def search(q: str, b=In):
    if len(q.strip()) < 2:
        return []
    p = like(q.strip())
    out = [{"page": "apps", "ref": x["app"], "title": x["name"] or x["app"], "detail": x["app"], "icon": "package"}
           for x in await db.rows("SELECT DISTINCT ON (app) app, body->>'name' AS name FROM records WHERE kind='app' "
                                  "AND words LIKE %s ORDER BY app, at DESC LIMIT 5", p)]
    out += [{"page": "traffic", "ref": x["host"], "title": x["host"], "detail": f"{x['n']} connections", "icon": "globe"}
            for x in await db.rows("SELECT host, count(*) AS n FROM records WHERE host LIKE %s GROUP BY 1 "
                                   "ORDER BY 2 DESC LIMIT 5", p)]
    out += [{"page": "findings", "ref": str(x["id"]), "title": x["title"], "detail": x["app"] or "", "icon": "list-checks"}
            for x in await db.rows("SELECT id,title,app FROM findings WHERE lower(title) LIKE %s LIMIT 5", p)]
    page = {"tower.seen": "towers", "wifi.seen": "wifi", "nfc.read": "nfc", "capture": "radio", "session": "live"}
    out += [{"page": page[x["kind"]], "ref": str(x["id"]), "icon": "radio",
             "title": x["body"].get("name") or x["body"].get("ssid") or x["body"].get("operator") or x["kind"],
             "detail": x["at"].strftime("%-d %b %Y")}
            for x in await db.rows("SELECT id,kind,at,body FROM records WHERE kind=ANY(%s) AND words LIKE %s "
                                   "ORDER BY at DESC LIMIT 6", list(page), p)]
    return out


# Apps, servers, timeline --------------------------------------------------------------------


@app.get("/api/apps")
async def apps(device: str | None = None, b=In):
    d, a = ("AND device=%s", [device]) if device else ("", [])
    return await db.rows(
        f"""WITH info AS (SELECT DISTINCT ON (app) app, body, at FROM records WHERE kind='app' {d} ORDER BY app, at DESC),
                 net AS (SELECT app, count(*) AS connections, count(DISTINCT host) AS servers, max(at) AS last, min(at) AS first,
                                sum((body->>'out')::bigint) AS out, sum((body->>'in')::bigint) AS "in",
                                count(*) FILTER (WHERE body->>'screen'='false') AS screen_off
                         FROM records WHERE kind='flow' {d} GROUP BY app),
                 f AS (SELECT app, count(*) AS n FROM findings WHERE state IN ('open','suggested') {d} GROUP BY app)
            SELECT coalesce(info.app, net.app) AS pkg, coalesce(info.body->>'name', info.app, net.app) AS name,
                   info.body->>'version' AS version, info.body->>'category' AS category, coalesce(net.connections,0) AS connections,
                   coalesce(net.servers,0) AS servers, net.first, coalesce(net.last, info.at) AS last, net.out, net.in,
                   coalesce(net.screen_off,0) AS screen_off, coalesce(f.n,0) AS findings
            FROM info FULL JOIN net ON net.app=info.app LEFT JOIN f ON f.app=coalesce(info.app, net.app)
            ORDER BY findings DESC, connections DESC""", *a * 3)


@app.get("/api/apps/names")
async def app_names(b=In):
    return {r["app"]: r["name"] for r in await db.rows("SELECT DISTINCT ON (app) app, body->>'name' AS name FROM records WHERE kind='app' AND body->>'name' IS NOT NULL ORDER BY app, at DESC")}


@app.get("/api/apps/{pkg}")
async def one_app(pkg: str, device: str | None = None, b=In):
    d, a = ("AND device=%s", [device]) if device else ("", [])
    info = await db.row(f"SELECT body,at,device FROM records WHERE kind='app' AND app=%s {d} ORDER BY at DESC LIMIT 1", pkg, *a)
    hosts = await db.rows(
        f"""SELECT host, count(*) AS n, min(at) AS first, max(at) AS last, sum((body->>'out')::bigint) AS out,
                   sum((body->>'in')::bigint) AS "in", max(body->>'tracker') AS tracker
            FROM records WHERE kind='flow' AND app=%s AND host IS NOT NULL {d} GROUP BY 1 ORDER BY 2 DESC LIMIT 200""", pkg, *a)
    hours = await db.rows(f"SELECT extract(hour FROM at)::int AS h, count(*) AS n FROM records WHERE kind='flow' AND app=%s {d} GROUP BY 1", pkg, *a)
    if not info and not hosts:
        raise HTTPException(404, "Nothing is stored about this app")
    return {"pkg": pkg, "info": info["body"] if info else {}, "seen": info["at"] if info else None, "servers": hosts,
            "hours": [next((h["n"] for h in hours if h["h"] == i), 0) for i in range(24)],
            "changes": await db.rows(f"SELECT id,at,body FROM records WHERE kind='app.change' AND app=%s {d} ORDER BY at DESC LIMIT 100", pkg, *a),
            "findings": await db.rows(f"SELECT id,title,severity,state,at FROM findings WHERE app=%s AND state<>'dismissed' {d} ORDER BY at DESC", pkg, *a),
            "versions": [r["v"] for r in await db.rows(
                "SELECT body->>'version' AS v, min(at) AS f FROM records WHERE kind='flow' AND app=%s AND body ? 'version' GROUP BY 1 ORDER BY 2", pkg)]}


@app.get("/api/servers/{host}")
async def server(host: str, b=In):
    return {
        "host": host,
        "info": await db.row("SELECT body FROM records WHERE kind='server' AND host=%s ORDER BY at DESC LIMIT 1", host),
        "certs": await db.rows("SELECT id,at,body FROM records WHERE kind='cert' AND host=%s ORDER BY at DESC LIMIT 20", host),
        "apps": await db.rows("SELECT app, count(*) AS n, min(at) AS first, max(at) AS last FROM records WHERE kind='flow' "
                              "AND host=%s GROUP BY 1 ORDER BY 2 DESC", host),
        "endpoints": await db.rows(
            """SELECT body->>'method' AS method, split_part(body->>'path','?',1) AS path, count(*) AS n, max(at) AS last
               FROM records WHERE kind='http' AND host=%s GROUP BY 1,2 ORDER BY 3 DESC LIMIT 100""", host)}


@app.get("/api/timeline")
async def timeline(day: datetime, device: str | None = None, b=In):
    """One day. Connections are counted per 10 minutes, everything rarer is listed."""
    d, a = ("AND device=%s", [device]) if device else ("", [])
    until = day + timedelta(days=1)
    lanes = await db.rows(
        f"""SELECT kind, floor(extract(epoch FROM at-%s)/600)::int AS slot, count(*) AS n FROM records
            WHERE at>=%s AND at<%s {d} GROUP BY 1,2 ORDER BY 1,2""", day, day, until, *a)
    rare = [k for k in KIND_OF if k not in ("flow", "http", "sat.seen", "tower.seen", "wifi.seen", "sat.fix")]
    return {"lanes": lanes, "items": await db.rows(
        f"SELECT {COLS} FROM records WHERE at>=%s AND at<%s AND kind=ANY(%s) {d} ORDER BY at LIMIT 500", day, until, rare, *a)}


# Towers and Wi-Fi -----------------------------------------------------------------------------


@app.get("/api/towers")
async def towers(device: str | None = None, since: datetime | None = None, until: datetime | None = None, b=In):
    """Cells grouped by tower. The position is an estimate from the strongest readings, unless the phone sent one."""
    w, a = where(**{"device": device, "at>=%s": since, "at<%s": until})
    w = w.replace(" WHERE ", " AND ")
    cells = await db.rows(
        f"""SELECT concat_ws('-', body->>'mcc', body->>'mnc', body->>'tac', body->>'cid') AS cell, body->>'mcc' AS mcc,
              body->>'mnc' AS mnc, body->>'tac' AS tac, body->>'cid' AS cid, max(body->>'radio') AS radio,
              max(body->>'operator') AS operator, count(*) AS n, min(at) AS first, max(at) AS last,
              max((body->>'dbm')::int) AS best, avg((body->>'dbm')::int)::int AS mean,
              coalesce(max((body->>'cell_lat')::float), sum(lat*power(10,(body->>'dbm')::float/20))/nullif(sum(power(10,(body->>'dbm')::float/20)) FILTER (WHERE lat IS NOT NULL),0)) AS lat,
              coalesce(max((body->>'cell_lon')::float), sum(lon*power(10,(body->>'dbm')::float/20))/nullif(sum(power(10,(body->>'dbm')::float/20)) FILTER (WHERE lat IS NOT NULL),0)) AS lon,
              bool_or(body ? 'cell_lat') AS known, coalesce(greatest((max(lat)-min(lat))*111320, (max(lon)-min(lon))*111320*cos(radians(avg(lat)))),0)::int AS spread
            FROM records WHERE kind='tower.seen' AND body->>'dbm' ~ '^-?[0-9]+$' {w} GROUP BY 1,2,3,4,5 ORDER BY n DESC LIMIT 3000""", *a)
    points = await db.rows(
        f"""SELECT at, lat, lon, rounded_m, (body->>'dbm')::int AS dbm, body->>'radio' AS radio,
              concat_ws('-', body->>'mcc', body->>'mnc', body->>'tac', body->>'cid') AS cell FROM records
            WHERE kind='tower.seen' AND lat IS NOT NULL AND body->>'dbm' ~ '^-?[0-9]+$' {w} ORDER BY at DESC LIMIT 5000""", *a)
    alerts = await db.rows(f"SELECT {COLS} FROM records WHERE kind='tower.alert' {w} ORDER BY at DESC LIMIT 100", *a)
    return {"cells": cells, "readings": points, "alerts": alerts}


@app.get("/api/wifi")
async def wifi(device: str | None = None, b=In):
    w, a = where(device=device)
    w = w.replace(" WHERE ", " AND ")
    nets = await db.rows(
        f"""SELECT body->>'bssid' AS bssid, (array_agg(body->>'ssid' ORDER BY at DESC))[1] AS ssid,
              (array_agg(body->>'security' ORDER BY at DESC))[1] AS security, (array_agg((body->>'channel')::int ORDER BY at DESC))[1] AS channel,
              max((body->>'dbm')::int) AS best, count(*) AS n, min(at) AS first, max(at) AS last,
              (array_agg(lat ORDER BY (body->>'dbm')::int DESC) FILTER (WHERE lat IS NOT NULL))[1] AS lat,
              (array_agg(lon ORDER BY (body->>'dbm')::int DESC) FILTER (WHERE lat IS NOT NULL))[1] AS lon,
              max(rounded_m) AS rounded_m, count(DISTINCT (round(lat::numeric,4),round(lon::numeric,4))) FILTER (WHERE lat IS NOT NULL) AS spots,
              sum(lat*power(10,(body->>'dbm')::float/20))/nullif(sum(power(10,(body->>'dbm')::float/20)) FILTER (WHERE lat IS NOT NULL),0) AS mid_lat,
              sum(lon*power(10,(body->>'dbm')::float/20))/nullif(sum(power(10,(body->>'dbm')::float/20)) FILTER (WHERE lat IS NOT NULL),0) AS mid_lon,
              coalesce(greatest((max(lat)-min(lat))*111320, (max(lon)-min(lon))*111320*cos(radians(avg(lat)))),0)::int AS spread
            FROM records WHERE kind='wifi.seen' AND body->>'channel' ~ '^[0-9]+$' AND body->>'dbm' ~ '^-?[0-9]+$' {w}
            GROUP BY 1 ORDER BY last DESC LIMIT 2000""", *a)
    return {"networks": nets, "alerts": await db.rows(f"SELECT {COLS} FROM records WHERE kind='wifi.alert' {w} ORDER BY at DESC LIMIT 100", *a)}


# Capture sequences and what arrives now ------------------------------------------------------------


@app.get("/api/sessions")
async def sessions(device: str | None = None, b=In):
    w, a = where(device=device)
    return await db.rows(
        f"""SELECT s.id, s.device, s.at, s.body, x.n AS records, x.flows, x.requests,
              (SELECT json_build_object('id',a.id,'state',a.state) FROM ai_runs a WHERE a.source->>'session'=s.id::text ORDER BY a.at DESC LIMIT 1) AS run
            FROM records s LEFT JOIN LATERAL (SELECT count(*) AS n, count(*) FILTER (WHERE kind='flow') AS flows,
              count(*) FILTER (WHERE kind='http') AS requests FROM records r WHERE r.session=s.id) x ON true
            {w + ' AND' if w else 'WHERE'} s.kind='session' ORDER BY s.at DESC LIMIT 200""".replace("device=%s", "s.device=%s"), *a)


@app.get("/api/live")
async def live(request: Request, b=In):
    """Server-sent events: records as they arrive, devices connecting, runs moving on."""

    async def events():
        async with db.redis.pubsub() as p:
            await p.subscribe("live")
            on = [k.decode().split(":", 1)[1] async for k in db.redis.scan_iter("live:*")]
            yield f"data: {json.dumps({'type': 'hello', 'live': on})}\n\n"
            async for k in db.redis.scan_iter("scan:*"):  # scans that are running already
                if now := await db.redis.get(k):
                    yield f"data: {now.decode()}\n\n"
            quiet = 0
            while not await request.is_disconnected():
                m = await p.get_message(ignore_subscribe_messages=True, timeout=5)
                if m:
                    yield f"data: {m['data'].decode()}\n\n"
                else:
                    quiet += 1
                    yield ": still here\n\n"
                    if quiet % 12 == 0 and not await db.row("SELECT 1 AS x FROM browsers WHERE id=%s AND ended IS NULL", b["id"]):
                        return

    return StreamingResponse(events(), media_type="text/event-stream",
                             headers={"Cache-Control": "no-store", "X-Accel-Buffering": "no"})


# Findings -------------------------------------------------------------------------------------------


@app.get("/api/findings")
async def findings(device: str | None = None, state: str | None = None, b=In):
    w, a = where(**{"f.device=%s": device, "f.state=%s": state})
    return await db.rows(
        f"""SELECT f.*, (SELECT json_agg(json_build_object('id',r.id,'kind',r.kind,'at',r.at,'app',r.app,'host',r.host,'body',r.body))
              FROM records r WHERE r.id=ANY(f.evidence)) AS proof
            FROM findings f{w + ' AND' if w else ' WHERE'} f.state<>'dismissed'
            ORDER BY (f.state='suggested') DESC, (f.state='open') DESC, f.at DESC LIMIT 500""", *a)


class FindingIn(BaseModel):
    title: str = Field(min_length=1, max_length=300)
    detail: str = Field("", max_length=4000)
    severity: Literal["stop", "leak", "wait", "ok"] = "wait"
    area: str | None = None
    app: str | None = None
    target: str | None = None
    next: str = Field("", max_length=2000)
    evidence: list[uuid.UUID] = []


@app.post("/api/findings")
async def add_finding(f: FindingIn, b=In):
    proof = await db.row("SELECT device FROM records WHERE id=ANY(%s) LIMIT 1", f.evidence)
    r = await db.row(
        "INSERT INTO findings (id,device,app,target,title,detail,severity,area,by,next,evidence,at) "
        "VALUES (%s,%s,%s,%s,%s,%s,%s,%s,'you',%s,%s,now()) RETURNING id",
        uuid.uuid4(), proof and proof["device"], f.app, f.target, f.title, f.detail, f.severity, f.area, f.next, f.evidence)
    return r


class FindingState(BaseModel):
    state: Literal["open", "accepted", "fixed", "dismissed"]


@app.patch("/api/findings/{ident}")
async def change_finding(ident: uuid.UUID, s: FindingState, b=In):
    f = await db.row("UPDATE findings SET state=%s, changed=now() WHERE id=%s RETURNING title, evidence", s.state, ident)
    if not f:
        raise HTTPException(404, "No such finding")
    await db.audit(b["name"], f"Finding set to {s.state}", title=f["title"])
    return {"ok": True}


# TLS key log ------------------------------------------------------------------------------------------
#
# A key log decrypts real captured traffic, so it is kept encrypted at rest (crypto.box, the server's own store key),
# scoped to the signed-in user, and never logged or returned: callers see only counts and, per connection, whether it
# opened and why not. The packets to open are a pcap the browser uploads, since the server does not yet store the
# phone's captured packets.

MOST_KEYLOG = 8 << 20
MOST_PCAP = 64 << 20


def _keylog_key(b) -> str:
    return f"keylog:{b['name']}"


async def _stored_keylog(b) -> str:
    packed = await db.setting(_keylog_key(b))
    if not packed:
        return ""
    try:
        return crypto.unbox(crypto.unb64(packed)).decode("ascii", "replace")
    except Exception:
        return ""


class KeyLogIn(BaseModel):
    text: str = Field(max_length=MOST_KEYLOG)


@app.get("/api/keylog")
async def keylog_state(b=In):
    return keylog.keylog_summary(await _stored_keylog(b))


@app.post("/api/keylog")
async def keylog_import(k: KeyLogIn, b=In):
    if keylog.keylog_summary(k.text)["total"] == 0:
        raise HTTPException(400, "That text has no TLS keys (SSLKEYLOGFILE format expected)")
    merged = (await _stored_keylog(b) + "\n" + k.text).strip()[-MOST_KEYLOG:]
    await db.set_setting(_keylog_key(b), crypto.b64(crypto.box(merged.encode())))
    return keylog.keylog_summary(merged)


@app.delete("/api/keylog")
async def keylog_clear(b=In):
    await db.run("DELETE FROM settings WHERE key=%s", _keylog_key(b))
    return {"ok": True}


@app.post("/api/keylog/decrypt")
async def keylog_decrypt(request: Request, b=In):
    text = await _stored_keylog(b)
    if not text:
        raise HTTPException(400, "Import a key log first")
    pcap = await request.body()
    if len(pcap) > MOST_PCAP:
        raise HTTPException(413, "That capture is too large")
    return keylog.decrypt_pcap(pcap, text)


# Collections -------------------------------------------------------------------------------------------

STEPS = ["scope", "package", "baseline", "readable", "capture", "triage", "map", "analyse", "evidence", "report"]


class CollectionIn(BaseModel):
    name: str = Field(min_length=1, max_length=120)
    why: str = Field("", max_length=1000)
    scope: dict = {}
    done: list[str] = []


class Item(BaseModel):
    ref_kind: Literal["record", "finding", "app", "server", "run"]
    ref: str = Field(max_length=300)
    title: str = Field(max_length=300)
    note: str = Field("", max_length=2000)


@app.get("/api/collections")
async def collections(b=In):
    return await db.rows("SELECT c.*, (SELECT count(*) FROM collection_items i WHERE i.collection=c.id) AS items "
                         "FROM collections c ORDER BY at DESC")


@app.post("/api/collections")
async def add_collection(c: CollectionIn, b=In):
    r = await db.row("INSERT INTO collections (name,why,scope) VALUES (%s,%s,%s) RETURNING id", c.name, c.why, Jsonb(c.scope))
    await db.audit(b["name"], "Made a collection", collection=str(r["id"]), name=c.name)
    return r


async def whole_collection(ident: uuid.UUID) -> dict:
    c = await db.row("SELECT * FROM collections WHERE id=%s", ident)
    if not c:
        raise HTTPException(404, "No such collection")
    items = await db.rows("SELECT * FROM collection_items WHERE collection=%s ORDER BY at", ident)
    ids = [uuid.UUID(i["ref"]) for i in items if i["ref_kind"] == "record"]
    found = {str(r["id"]): r for r in await db.rows(f"SELECT {COLS} FROM records WHERE id=ANY(%s)", ids)}
    for i in items:
        i["record"] = found.get(i["ref"])
        i["gone"] = i["ref_kind"] == "record" and i["record"] is None
    apps = [i["ref"] for i in items if i["ref_kind"] == "app"]
    fids = [uuid.UUID(i["ref"]) for i in items if i["ref_kind"] == "finding"]
    return {**c, "items": items, "findings": await db.rows(
        "SELECT * FROM findings WHERE state NOT IN ('dismissed','suggested') AND (id=ANY(%s) OR app=ANY(%s) OR evidence && %s) ORDER BY at DESC",
        fids, apps, ids),
        "log": await db.rows("SELECT at,who,what,detail FROM audit WHERE detail->>'collection'=%s ORDER BY id DESC LIMIT 200", str(ident))}


@app.get("/api/collections/{ident}")
async def one_collection(ident: uuid.UUID, b=In):
    return await whole_collection(ident)


@app.put("/api/collections/{ident}")
async def change_collection(ident: uuid.UUID, c: CollectionIn, b=In):
    await db.run("UPDATE collections SET name=%s, why=%s, scope=%s, done=%s WHERE id=%s", c.name, c.why, Jsonb(c.scope),
                 [s for s in STEPS if s in c.done], ident)
    return {"ok": True}


@app.delete("/api/collections/{ident}")
async def delete_collection(ident: uuid.UUID, b=Depends(proved)):
    await db.run("DELETE FROM collections WHERE id=%s", ident)
    await db.audit(b["name"], "Deleted a collection", collection=str(ident))
    return {"ok": True}


def fingerprint(r: dict) -> str:
    """Covers everything the phone sent, and nothing the server added later."""
    return hashlib.sha256(json.dumps([str(r["id"]), r["device"], r["kind"], r["at"].isoformat(), r["body"],
                                      hashlib.sha256(bytes(r["sealed"] or b"")).hexdigest()], sort_keys=True).encode()).hexdigest()


@app.post("/api/collections/{ident}/items")
async def add_item(ident: uuid.UUID, i: Item, b=In):
    """A record in a collection becomes evidence, so no cleaning rule removes it."""
    sha = None
    if not await db.row("SELECT 1 AS x FROM collections WHERE id=%s", ident):
        raise HTTPException(404, "No such collection")
    if i.ref_kind == "record":
        try:
            sha = fingerprint(await record(uuid.UUID(i.ref)))
        except ValueError as e:
            raise HTTPException(400, "Not a record id") from e
        await db.run("UPDATE records SET evidence=true WHERE id=%s", uuid.UUID(i.ref))
    await db.run("INSERT INTO collection_items (collection,ref_kind,ref,title,note,sha) VALUES (%s,%s,%s,%s,%s,%s) "
                 "ON CONFLICT (collection,ref_kind,ref) DO UPDATE SET note=excluded.note", ident, i.ref_kind, i.ref, i.title, i.note, sha)
    await db.audit(b["name"], "Added an item", collection=str(ident), title=i.title, sha=sha)
    return {"ok": True}


@app.delete("/api/collections/{ident}/items")
async def remove_item(ident: uuid.UUID, ref_kind: str, ref: str, b=In):
    await db.run("DELETE FROM collection_items WHERE collection=%s AND ref_kind=%s AND ref=%s", ident, ref_kind, ref)
    if ref_kind == "record":
        await db.run("UPDATE records SET evidence=false WHERE id::text=%s AND NOT EXISTS "
                     "(SELECT 1 FROM collection_items WHERE ref_kind='record' AND ref=%s)", ref, ref)
    await db.audit(b["name"], "Removed an item", collection=str(ident), ref=ref)
    return {"ok": True}


@app.get("/api/collections/{ident}/export")
async def export_collection(ident: uuid.UUID, format: Literal["pdf", "zip", "sarif"], request: Request, b=Depends(proved)):
    c = await whole_collection(ident)
    key = await contents_key(b, request)
    full = []
    for i in c["items"]:
        if i["record"]:
            r = await record(uuid.UUID(i["ref"]))
            files = await db.rows("SELECT f.sha,f.size FROM record_files x JOIN files f ON f.sha=x.sha WHERE x.record=%s AND f.complete", r["id"])
            full.append({**r, "contents": await open_contents(r, key), "sha": fingerprint(r), "was": i["sha"], "files": files,
                         "title": i["title"], "note": i["note"]})
    data, media, name = await asyncio.to_thread(export.make, format, c, full)
    await db.audit(b["name"], f"Exported as {format.upper()}", collection=str(ident), sha=hashlib.sha256(data).hexdigest())
    return StreamingResponse(iter([data]), media_type=media, headers={"Content-Disposition": f'attachment; filename="{name}"'})


# Compare --------------------------------------------------------------------------------------------------


@app.get("/api/compare")
async def compare(by: Literal["device", "version"], left: str, right: str, app: str | None = None, b=In):
    """Servers contacted by two devices, or by two versions of one app."""
    if by == "version" and not app:
        raise HTTPException(400, "Choose an app")
    col = "device" if by == "device" else "body->>'version'"
    extra, a = (" AND app=%s", [app]) if app else ("", [])
    found = await db.rows(
        f"""SELECT host, app, {col} AS side, count(*) AS n, sum((body->>'out')::bigint) AS out, sum((body->>'in')::bigint) AS "in",
              max(body->>'tracker') AS tracker, count(*) FILTER (WHERE body->>'screen'='false') AS screen_off
            FROM records WHERE kind='flow' AND host IS NOT NULL AND {col} IN (%s,%s){extra} GROUP BY 1,2,3""", left, right, *a)
    table: dict = {}
    for r in found:
        table.setdefault((r["host"], r["app"]), {"host": r["host"], "app": r["app"], "tracker": r["tracker"]})[
            "left" if r["side"] == left else "right"] = {k: r[k] for k in ("n", "out", "in", "screen_off")}
    info = {}
    if by == "version":
        for side, v in (("left", left), ("right", right)):
            x = await db.row("SELECT body FROM records WHERE kind IN ('app','app.change') AND app=%s AND body->>'version'=%s ORDER BY kind, at DESC LIMIT 1", app, v)
            info[side] = x["body"] if x else None
    return {"rows": sorted(table.values(), key=lambda r: (("left" in r) == ("right" in r), r["host"])), "info": info}


# Devices ------------------------------------------------------------------------------------------------------


@app.get("/api/devices")
async def devices(b=In):
    found = await db.rows(
        """SELECT d.id,d.name,d.kind,d.model,d.state,d.approves,d.paired_at,d.last_seen,d.last_route,
             CASE WHEN d.state='pending' THEN d.digits END AS digits,
             (SELECT count(*) FROM records r WHERE r.device=d.id) AS records,
             (SELECT json_agg(x) FROM (SELECT received,route,live,bytes,stored,duplicates,refused FROM batches
                WHERE device=d.id ORDER BY received DESC LIMIT 12) x) AS batches,
             (SELECT json_agg(x) FROM (SELECT id,record,kind,reason,at FROM refusals WHERE device=d.id AND NOT seen ORDER BY at DESC LIMIT 20) x) AS refusals
           FROM devices d WHERE d.state<>'removed' ORDER BY d.paired_at""")
    for d in found:
        d["live"] = bool(await db.redis.exists(f"live:{d['id']}"))
    return found


@app.post("/api/devices/code", dependencies=[Depends(domain_only)])
async def pairing_code(b=Depends(proved)):
    """What the QR code holds. The code works once, for 5 minutes."""
    code = secrets.token_urlsafe(16)
    await db.redis.set(f"pair:{hashlib.sha256(code.encode()).hexdigest()}", "1", ex=300)
    key = await db.setting("server_key")
    lan = await db.setting("lan_address")
    qr = {"backchatter": 1, "url": config.ORIGIN, "key": key, "code": code} | ({"lan": lan} if lan else {})
    return {"qr": json.dumps(qr, separators=(",", ":")),
            "url": config.ORIGIN, "code": code, "key": key, "seconds": 300}


class DeviceIn(BaseModel):
    name: str | None = Field(None, min_length=1, max_length=60)
    confirm: bool = False


@app.patch("/api/devices/{ident}")
async def change_device(ident: str, d: DeviceIn, request: Request, b=Depends(proved)):
    if d.confirm:
        domain_only(request)
        await db.run("UPDATE devices SET state='active' WHERE id=%s AND state='pending'", ident)
        await db.audit(b["name"], "Confirmed a device", device=ident)
    if d.name:
        await db.run("UPDATE devices SET name=%s WHERE id=%s", d.name, ident)
    return {"ok": True}


@app.delete("/api/devices/{ident}", dependencies=[Depends(domain_only)])
async def remove_device(ident: str, records: bool = False, b=Depends(proved)):
    """The device can't send any more. Its records stay, unless asked otherwise. Evidence always stays."""
    await db.run("UPDATE devices SET state='removed' WHERE id=%s", ident)
    n = await db.run("DELETE FROM records WHERE device=%s AND NOT evidence", ident) if records else 0
    await db.audit(b["name"], "Removed a device", device=ident, deleted=n)
    return {"deleted": n}


@app.post("/api/devices/{ident}/refusals/seen")
async def refusals_seen(ident: str, b=In):
    await db.run("UPDATE refusals SET seen=true WHERE device=%s", ident)
    return {"ok": True}


# Cleaning ---------------------------------------------------------------------------------------------------------


@app.get("/api/cleaning")
async def cleaning_state(b=In):
    rules = cleaning.DEFAULT_RULES | await db.setting("rules", {})
    counts = {r["kind"]: r for r in await db.rows("SELECT kind,count(*) AS n,min(at) AS oldest FROM records GROUP BY 1")}
    keep = await cleaning.periods()
    return {
        "rules": [{"id": k, "name": n, "on": rules[k], "fixed": not can} for k, (n, can) in cleaning.RULES.items()],
        "keep": [{"name": n, "days": keep[n], "default": d, "records": sum(counts[k]["n"] for k in ks if k in counts),
                  "oldest": min((counts[k]["oldest"] for k in ks if k in counts), default=None)}
                 for n, (ks, d) in cleaning.KEEP_GROUPS.items()],
        "runs": await db.rows("SELECT * FROM cleanings ORDER BY id DESC LIMIT 30"),
        "files_through_tunnel": await db.setting("files_through_tunnel", False),
        "jobs": await db.rows("SELECT * FROM jobs")}


class CleaningIn(BaseModel):
    rules: dict[str, bool] | None = None
    keep: dict[str, int | None] | None = None
    files_through_tunnel: bool | None = None


@app.put("/api/cleaning")
async def change_cleaning(c: CleaningIn, b=Depends(proved)):
    if c.rules is not None:
        await db.set_setting("rules", {k: v for k, v in c.rules.items() if k in cleaning.RULES and cleaning.RULES[k][1]})
    if c.keep is not None:
        if any(v is not None and not 1 <= v <= 36500 for v in c.keep.values()):
            raise HTTPException(400, "A period is at least 1 day")
        await db.set_setting("keep", {k: v for k, v in c.keep.items() if k in cleaning.KEEP_GROUPS})
    if c.files_through_tunnel is not None:
        await db.set_setting("files_through_tunnel", c.files_through_tunnel)
    await db.audit(b["name"], "Changed the cleaning settings", **c.model_dump(exclude_none=True))
    return {"ok": True}


@app.post("/api/jobs/{name}")
async def run_job(name: Literal["cleaning", "backup", "orbits"], b=Depends(proved)):
    """Ask the worker to do a nightly job now. It looks every few seconds."""
    await db.redis.set(f"run:{name}", "1", ex=600)
    await db.audit(b["name"], f"Started the {name} job")
    return {"ok": True}


class Trial(BaseModel):
    text: str = Field(max_length=20_000)


@app.post("/api/cleaning/try")
async def try_cleaning(t: Trial, b=In):
    c = await Cleaner.load()
    await c.prepare(t.text)
    try:
        v = json.dumps(c.value(json.loads(t.text)), indent=2, ensure_ascii=False)
    except ValueError:
        v = c.text(t.text)
    return {"text": c.macs(v), "changed": c.count}


# NFC library ---------------------------------------------------------------------------------------------------------


class TagIn(BaseModel):
    name: str = Field(min_length=1, max_length=80)
    type: str = Field(max_length=20)
    ndef: str = Field(max_length=12_000)
    lock: bool = False


def tag_out(t: dict) -> dict:
    return {**t, "ndef": base64.b64encode(crypto.unbox(bytes(t["ndef"]))).decode()}


@app.get("/api/tags")
async def tags(b=In):
    return [tag_out(t) for t in await db.rows("SELECT * FROM tags ORDER BY changed DESC")]


def ndef_bytes(t: TagIn) -> bytes:
    try:
        return base64.b64decode(t.ndef, validate=True)
    except ValueError as e:
        raise HTTPException(400, "The tag's bytes are not base64") from e


@app.post("/api/tags")
async def add_tag(t: TagIn, b=In):
    return await db.row("INSERT INTO tags (name,type,ndef,lock) VALUES (%s,%s,%s,%s) RETURNING id", t.name, t.type,
                        crypto.box(ndef_bytes(t)), t.lock)


@app.put("/api/tags/{ident}")
async def change_tag(ident: uuid.UUID, t: TagIn, b=In):
    await db.run("UPDATE tags SET name=%s,type=%s,ndef=%s,lock=%s,rev=rev+1,changed=now() WHERE id=%s", t.name, t.type,
                 crypto.box(ndef_bytes(t)), t.lock, ident)
    return {"ok": True}


@app.post("/api/tags/{ident}/written")
async def tag_written(ident: uuid.UUID, b=In):
    await db.run("UPDATE tags SET written=written+1, rev=rev+1, changed=now() WHERE id=%s", ident)
    return {"ok": True}


@app.delete("/api/tags/{ident}")
async def delete_tag(ident: uuid.UUID, b=In):
    await db.run("DELETE FROM tags WHERE id=%s", ident)
    return {"ok": True}


class ReadIn(BaseModel):
    """A tag read in this browser (Chrome on Android)."""

    ndef: str = Field("", max_length=12_000)
    uid: str | None = Field(None, max_length=40)


async def store_read(body: dict):
    """Stored like a phone's read, under a device that stands for this web interface."""
    await db.run("INSERT INTO devices (id,name,kind,sign_key,seal_key,state,digits) VALUES ('web','Web interface','web','','','active','') "
                 "ON CONFLICT DO NOTHING")
    return await db.row("INSERT INTO records (id,device,kind,at,body,bytes,words) VALUES (%s,'web','nfc.read',now(),%s,%s,'') RETURNING id",
                        uuid.uuid4(), Jsonb(body), len(body["ndef"]))


@app.post("/api/tags/reads")
async def add_read(r: ReadIn, b=In):
    return await store_read({"uid": r.uid, "ndef": r.ndef, "by": b["name"]})


class ReaderJob(BaseModel):
    """What the USB reader should do with the next tag laid on it."""

    do: Literal["read", "write"]
    ndef: str = Field("", max_length=12_000)
    lock: bool = False


@app.get("/api/tags/reader")
async def reader(b=In):
    """The USB reader's name, or null when none is connected."""
    return json.loads(await db.redis.get("nfc:reader") or "null")


@app.post("/api/tags/reader")
async def reader_job(j: ReaderJob, b=In):
    if not await db.redis.exists("nfc:reader"):
        raise HTTPException(409, "No USB reader is connected to the server")
    ident = str(uuid.uuid4())
    await db.redis.set(f"nfc:job:{ident}", json.dumps({"state": "waiting"}), ex=180)
    await db.redis.delete("nfc:jobs")  # one at a time, the newest wins
    await db.redis.rpush("nfc:jobs", json.dumps({"id": ident, **j.model_dump()}))
    await db.redis.expire("nfc:jobs", 60)
    return {"id": ident}


@app.get("/api/tags/reader/{ident}")
async def reader_answer(ident: uuid.UUID, b=In):
    r = json.loads(await db.redis.get(f"nfc:job:{ident}") or '{"state":"failed","why":"Nobody held a tag to the reader in time"}')
    if r["state"] == "done" and r.get("do") == "read":
        if await db.redis.set(f"nfc:stored:{ident}", "", ex=600, nx=True):
            row = await store_read({k: r[k] for k in ("uid", "ndef", "chip", "locked") if r.get(k) is not None} | {"by": "USB reader"})
            await db.redis.set(f"nfc:stored:{ident}", str(row["id"]), ex=600)
        r["record"] = (await db.redis.get(f"nfc:stored:{ident}") or b"").decode() or None
    return r


@app.exception_handler(Exception)
async def unexpected(request: Request, e: Exception):
    from fastapi.responses import JSONResponse

    return JSONResponse({"detail": "Something went wrong on the server. The api container's log has the details."}, 500)
