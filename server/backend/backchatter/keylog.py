"""Key logs for the owner: taking them in, finding the connections they open, and showing what those said.

A key log names a connection by its client random. The worker reads that from the first packets of each connection, a few
seconds after they arrive, so a log is matched without decrypting anything. Secrets, and what they open, never reach the
search, the AI, the audit log or a backup.
"""

import asyncio
import time
import uuid

from fastapi import APIRouter, Depends, HTTPException, Query, Request, Response

from . import db, packet_store, plain, tls
from .packet_store import PLACE
from .packets import flows_of, viewer

router = APIRouter(prefix="/api/packets")
MOST = 5 * 1024 * 1024
READ = 32 * 1024 * 1024  # of one connection
busy = asyncio.Semaphore(2)  # opening a large connection takes memory


async def load(run: int, n: int, most: int = READ, chunks: int = 1_000_000) -> tuple[list[tuple], bool]:
    """A connection's packets from its start, up to a limit. True when that was all."""
    places, size = [], 0
    for c in await db.rows("SELECT seq,size FROM packet_chunks WHERE run=%s AND flow=%s ORDER BY seq LIMIT %s", run, n, chunks + 1):
        if size + c["size"] > most and places or len(places) == chunks:
            return await fetch(run, n, places), False
        places.append(c["seq"])
        size += c["size"]
    return await fetch(run, n, places), True


async def fetch(run: int, n: int, places: list[int]) -> list[tuple]:
    rows = await db.rows(PLACE + "WHERE c.run=%s AND c.flow=%s AND c.seq=ANY(%s) ORDER BY c.seq", run, n, places)
    out = []
    for i in range(0, len(rows), 16):
        for data in await packet_store.read(rows[i:i + 16]):
            out += packet_store.packets(data)
    return out


# Which connections could be opened -----------------------------------------------------------


async def look(run: int, n: int, final: bool) -> None:
    """Read a connection's first packets and note its client random, or why there is none."""
    try:
        packets, _ = await load(run, n, 4 * 1024 * 1024, 8)
        state, why, random, name, more = await asyncio.to_thread(tls.look, packets)
    except packet_store.Damaged as e:
        state, why, random, name, more = "misfit", str(e), None, None, False
    if more and not final:
        return
    async with db.pool.connection() as c:
        # The connection may have been deleted meanwhile.
        if (await c.execute("UPDATE packet_flows SET looked=true WHERE run=%s AND n=%s", (run, n))).rowcount:
            await c.execute("INSERT INTO packet_tls (run,n,state,why,random,name) VALUES (%s,%s,%s,%s,%s,%s) ON CONFLICT (run,n) DO UPDATE SET "
                            "state=excluded.state, why=excluded.why, random=excluded.random, name=excluded.name", (run, n, state, why, random, name))


async def look_at_new(until: float) -> None:
    """All connections nobody looked at. One whose first packets may still come is left for later, for 2 minutes at most."""
    last = (0, -1)
    while time.monotonic() < until:
        found = await db.rows("SELECT run,n,coalesce(last_us,0) < extract(epoch FROM now()-interval '2 minutes')*1000000 AS final FROM packet_flows "
                              "WHERE NOT looked AND packets>0 AND (run,n)>(%s,%s) ORDER BY run,n LIMIT 200", *last)
        for f in found:
            await look(f["run"], f["n"], f["final"])
        if len(found) < 200:
            return
        last = found[-1]["run"], found[-1]["n"]


async def open_one(run: int, n: int) -> tuple[tls.Opened | None, bool]:
    """Decrypt a connection if its keys are here, and note how it went."""
    t = await db.row("SELECT t.random,f.packets FROM packet_tls t JOIN packet_flows f ON f.run=t.run AND f.n=t.n WHERE t.run=%s AND t.n=%s", run, n)
    random = bytes(t["random"]) if t and t["random"] else None
    secrets = (await packet_store.keys_of([random])).get(random) if random else None
    if not secrets:
        return None, True
    async with busy:
        try:
            packets, whole = await load(run, n)
            o = await asyncio.to_thread(tls.decrypt, packets, secrets)
        except packet_store.Damaged as e:
            o, whole = tls.Opened("misfit", str(e)), True
    await db.run("UPDATE packet_tls SET state=%s,why=%s,tried=%s WHERE run=%s AND n=%s", o.state, o.why, t["packets"], run, n)
    return o, whole


async def open_due(until: float) -> None:
    """Connections whose keys are here and that grew since the last try: when they pause, or at twice the packets."""
    for f in await db.rows("SELECT t.run,t.n FROM packet_tls t JOIN packet_flows f ON f.run=t.run AND f.n=t.n WHERE t.random IN (SELECT random FROM packet_keys) AND f.packets>t.tried "
                           "AND (t.tried=0 OR f.packets>2*t.tried OR f.last_us < extract(epoch FROM now()-interval '20 seconds')*1000000) LIMIT 500"):
        if time.monotonic() > until:
            return
        await open_one(f["run"], f["n"])


async def work(seconds: float = 20) -> None:
    """The worker's turn, every few seconds."""
    until = time.monotonic() + seconds
    await look_at_new(until)
    await open_due(until)
    await packet_store.prune_keys()


# Routes ----------------------------------------------------------------------------------------

STORED = "EXISTS (SELECT 1 FROM packet_chunks c WHERE c.run=f.run AND c.flow=f.n)"
ROW = ("SELECT f.record AS id, r.device, f.app, coalesce(f.host,t.name) AS host, f.first_us AS first, f.last_us AS last, f.packets, f.bytes, coalesce(t.state,'new') AS state, "
       "coalesce(t.why,'') AS why, EXISTS (SELECT 1 FROM records x WHERE x.id=f.record) AS recorded FROM packet_flows f JOIN packet_runs r ON r.id=f.run LEFT JOIN packet_tls t ON t.run=f.run AND t.n=f.n ")


@router.post("/keys")
async def take_keys(request: Request, b=Depends(viewer)):
    """Import a key log, sent as plain text. The answer says what it opened."""
    body = bytearray()
    async for part in request.stream():
        body += part
        if len(body) > MOST:
            raise HTTPException(413, "A key log can have 5 MB at most. Remove old lines and try again.")
    try:
        lines = bytes(body).decode("utf-16" if body[:2] in (b"\xff\xfe", b"\xfe\xff") else "utf-8-sig", "replace").splitlines()
    except UnicodeDecodeError as e:
        raise HTTPException(400, "This is not text") from e
    found, used, other = await asyncio.to_thread(packet_store.read_log, lines)
    if not found:
        raise HTTPException(400, "No usable line found. Each should look like CLIENT_RANDOM, 64 hex digits, then the secret.")
    rows = await asyncio.to_thread(packet_store.seal_keys, dict(sorted(found.items())))
    async with db.pool.connection() as c:
        await packet_store.save_keys(c, rows)
    randoms = list({r for r, _ in found})
    until = time.monotonic() + 20
    await look_at_new(until)
    for f in await db.rows("SELECT run,n FROM packet_tls WHERE random=ANY(%s) AND tried=0 ORDER BY run DESC,n DESC", randoms):
        if time.monotonic() > until:
            break  # the worker does the rest
        await open_one(f["run"], f["n"])
    await packet_store.mark_keys()
    fits = await db.rows(ROW.replace("SELECT ", "SELECT t.random, t.tried=0 AS later, ", 1) + f"WHERE t.random=ANY(%s) AND {STORED} ORDER BY f.last_us DESC", randoms)
    hit = {bytes(f.pop("random")) for f in fits}
    later = sum(f.pop("later") for f in fits)
    await db.audit(b["name"], "Imported a key log", lines=used, opened=sum(f["state"] in ("open", "gap") for f in fits))
    return {"lines": used, "ignored": other, "sessions": len(randoms), "waiting": len(randoms) - len(hit), "matched": len(fits), "later": later,
            "opened": sum(f["state"] == "open" for f in fits), "failed": [f for f in fits if f["state"] != "open"][:50], "states": await count()}


async def count(device: str | None = None) -> dict[str, int]:
    return {r["state"]: r["n"] for r in await db.rows(
        f"SELECT coalesce(t.state,'new') AS state, count(*) AS n FROM packet_flows f JOIN packet_runs r ON r.id=f.run LEFT JOIN packet_tls t ON t.run=f.run AND t.n=f.n "
        f"WHERE {STORED} {'AND r.device=%s' if device else ''} GROUP BY 1", *([device] if device else []))}


@router.get("/states")
async def states(device: str | None = None, state: str | None = None, limit: int = Query(300, ge=1, le=1000), b=Depends(viewer)):
    """Every connection with stored packets, and whether it can be read."""
    w, a = "", []
    for column, v in (("r.device", device), ("coalesce(t.state,'new')", state)):
        if v:
            w, a = f"{w} AND {column}=%s", [*a, v]
    return {"count": await count(device), "connections": await db.rows(ROW + f"WHERE {STORED}{w} ORDER BY f.last_us DESC LIMIT %s", *a, limit)}


async def chosen(record: uuid.UUID) -> dict:
    f = next((f for f in await flows_of(record) if f["packets"]), None)
    if not f:
        raise HTTPException(404, "No packets are stored for this")
    if not f["looked"]:
        await look(f["run"], f["n"], False)
    return f


@router.get("/flows/{record}/state")
async def state_of(record: uuid.UUID, b=Depends(viewer)):
    f = await chosen(record)
    return await db.row("SELECT state,why,random IS NOT NULL AND EXISTS (SELECT 1 FROM packet_keys k WHERE k.random=t.random) AS keys FROM packet_tls t WHERE run=%s AND n=%s",
                        f["run"], f["n"]) or {"state": "new", "why": "", "keys": False}


def parts(side: tls.Side) -> list[tls.Part]:
    """An unencrypted stream in the shape of an opened one."""
    out, end = [], 0
    for p in side.pieces():
        for i, at in enumerate(p.at):
            stop = p.at[i + 1] if i + 1 < len(p.at) else len(p.data)
            out.append(tls.Part(p.us[i], bytes(p.data[at:stop]), 0 if i else max(0, p.start - end)))
        end = p.start + len(p.data)
    return out


def head(x: dict | None) -> dict | None:
    return x and {"size": len(x["body"]), "type": plain.get(x["headers"], "content-type"), "cut": x["cut"]}


def full(x: dict | None) -> dict | None:
    return x and {"headers": x["headers"][:500], "missing": x["cut"], "body": plain.show(x["body"], plain.get(x["headers"], "content-encoding"))}


@router.get("/flows/{record}/plain")
async def opened(record: uuid.UUID, skip: int = Query(0, ge=0), one: int | None = Query(None, ge=0), b=Depends(viewer)):
    """What a connection said, 50 requests or turns at a time. `one` gives a request with its headers and contents."""
    f = await chosen(record)
    o, whole = await open_one(f["run"], f["n"])
    keys = bool(o)
    if not o:
        t = await db.row("SELECT state,why FROM packet_tls WHERE run=%s AND n=%s", f["run"], f["n"]) or {"state": "new", "why": ""}
        o = tls.Opened(t["state"], t["why"])
        if o.state == "other":
            try:
                packets, whole = await load(f["run"], f["n"])
            except packet_store.Damaged as e:
                raise HTTPException(409, f"{e}") from e
            if t := await asyncio.to_thread(tls.talk, packets):
                o.up, o.down = parts(t.up), parts(t.down)

    def put() -> dict:
        r = plain.read(o.up, o.down)
        if one is not None:
            if one >= len(r["requests"]):
                raise HTTPException(404, "This request is not stored any more")
            x = r["requests"][one]
            return {k: x[k] for k in ("at", "method", "url", "status")} | {"i": one, "req": full(x["req"]), "res": full(x["res"])}
        return {"state": o.state, "why": o.why, "keys": keys, "version": o.version, "cipher": o.cipher, "protocol": r["protocol"], "note": r["note"], "whole": whole,
                "requests": [{k: x[k] for k in ("at", "method", "url", "status")} | {"i": skip + i, "req": head(x["req"]), "res": head(x["res"])}
                             for i, x in enumerate(r["requests"][skip:skip + 50])],
                "turns": [{"at": x["at"], "out": x["out"], "lost": x["lost"], **plain.show(bytes(x["data"]))} for x in r["turns"][skip:skip + 50]],
                "more": max(len(r["requests"]), len(r["turns"])) > skip + 50}

    return await asyncio.to_thread(put)


@router.get("/flows/{record}/keylog")
async def keylog(record: uuid.UUID, b=Depends(viewer)):
    """This connection's own lines of the key log, for Wireshark."""
    f = await chosen(record)
    t = await db.row("SELECT random FROM packet_tls WHERE run=%s AND n=%s", f["run"], f["n"])
    text = packet_store.write_log(await packet_store.keys_of([bytes(t["random"])])) if t and t["random"] else ""
    if not text:
        raise HTTPException(404, "There are no keys for this connection")
    await db.audit(b["name"], "Downloaded a connection's keys", record=str(record))
    return Response(text, media_type="text/plain", headers={"Content-Disposition": f'attachment; filename="keys-{record}.log"', "Cache-Control": "no-store"})
