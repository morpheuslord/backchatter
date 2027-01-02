"""The only service phones talk to. It takes data in and gives back receipts.

Three narrow answers go the other way, each encrypted to the asking phone: what became of its capture sequences, the
NFC tag library, and sign-ins that are waiting for approval.
"""

import asyncio
import hashlib
import itertools
import json
import logging
import os
import re
import time
import uuid

from fastapi import FastAPI, HTTPException, Request, Response, WebSocket, WebSocketDisconnect
from psycopg.types.json import Jsonb
from starlette.requests import HTTPConnection

from . import config, crypto, db, packet_store, records
from .net import limit, visitor
from .net import route_of as door


def route_of(c: HTTPConnection) -> str:
    """Phones use the plain address at home and encrypt everything themselves, so for them it is the home network."""
    return "lan" if door(c) == "plain" else door(c)


app = FastAPI(title="Backchatter ingest", lifespan=db.lifespan, docs_url=None, redoc_url=None, openapi_url=None)

log = logging.getLogger("backchatter.ingest")
MAX_BATCH = 8 * 1024 * 1024
MAX_LINES = 5000
PART = 8 * 1024 * 1024
MAX_PARTS = 512  # 4 GB
TAKES = ["scan", "ble", "packets", "wifi.link"]  # what a phone may send here that older servers refuse


@app.get("/ingest/v1/health")
async def health():
    await db.row("SELECT 1 AS ok")
    await db.redis.ping()
    return {"ok": True}


async def body_of(request: Request, most: int) -> bytes:
    out = bytearray()
    async for chunk in request.stream():
        out += chunk
        if len(out) > most:
            raise HTTPException(413, "Too large")
    return bytes(out)


# Pairing ---------------------------------------------------------------------


@app.post("/ingest/v1/pair")
async def pair(request: Request):
    """Trade the one-time code from the QR for a paired device. The owner still has to confirm the digits."""
    if route_of(request) != "tunnel" and route_of(request) != "lab":  # its answer is not proved to be ours, so the phone must use the domain
        raise HTTPException(403, "Pair at the address that starts with https")
    await limit(f"pair:{visitor(request)}", 20, 300)
    try:
        b = json.loads(await body_of(request, 20_000))
        code, sign_key, seal_key = str(b["code"]), crypto.unb64(b["sign_key"]), crypto.unb64(b["seal_key"])
        name, kind = str(b["name"])[:60], b.get("kind", "phone")
        crypto.seal(b"", seal_key, "check")
        crypto.serialization.load_der_public_key(sign_key)
        if len(seal_key) != 32 or kind not in ("phone", "board"):
            raise ValueError
    except (KeyError, ValueError, TypeError, AttributeError) as e:
        raise HTTPException(400, "The pairing request is not complete") from e
    if not await db.redis.getdel(f"pair:{hashlib.sha256(code.encode()).hexdigest()}"):
        raise HTTPException(403, "This code is wrong, used or older than 5 minutes")
    device = f"{'bd' if kind == 'board' else 'ph'}_{uuid.uuid4().hex[:12]}"
    server = crypto.public_raw(crypto.private_key("ingest.key"))
    digits = crypto.digits(server, code, sign_key, seal_key)
    await db.run(
        "INSERT INTO devices (id,name,kind,model,sign_key,seal_key,approves,digits,last_route) "
        "VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s)",
        device, name, kind, str(b.get("model") or "")[:60] or None, sign_key, seal_key, bool(b.get("approves")), digits,
        route_of(request),
    )
    await db.redis.publish("live", json.dumps({"type": "pairing", "device": device}))
    contents = await db.setting("contents_key")
    return {"device": device, "digits": digits, "server_key": crypto.b64(server), "contents_key": contents}


# Signed requests -------------------------------------------------------------


async def device_row(device: str) -> dict:
    d = await db.row("SELECT * FROM devices WHERE id=%s", device)
    if not d or d["state"] == "removed":
        raise HTTPException(401, "This device is not paired")
    if d["state"] == "pending":
        raise HTTPException(409, "Confirm the six digits on the server first")
    return d


async def known(request: Request) -> None:
    """Turn strangers away before reading megabytes from them. The signature needs the whole body, so it comes after."""
    await device_row(request.headers.get("x-bc-device", ""))


async def signed(request: HTTPConnection, purpose: str, body: bytes) -> tuple[dict, str, str]:
    """Check the headers X-BC-Device, -Id, -Time and -Signature. Returns the device, the id and the time."""
    h = request.headers
    try:
        device, ident, when, sig = h["x-bc-device"], h["x-bc-id"], h["x-bc-time"], crypto.unb64(h["x-bc-signature"])
        int(when)
    except (KeyError, ValueError) as e:
        raise HTTPException(401, "The request is not signed") from e
    d = await device_row(device)
    try:
        crypto.verify(d["sign_key"], sig, crypto.signed_text(purpose, device, ident, when, body))
    except crypto.BadEnvelope as e:
        raise HTTPException(401, "The signature is wrong") from e
    request.state.asked = (d, purpose, ident, when)
    return d, ident, when


def mac(d: dict, purpose: str, ident: str, when: str, status: int, body: bytes) -> str:
    text = f"{crypto.info(f'answer {purpose}', d['id'], ident, when)} {status} {hashlib.sha256(body).hexdigest()}"
    return crypto.answer_mac(bytes(d["seal_key"]), d["id"], text.encode())


@app.middleware("http")
async def prove_answer(request: Request, call_next):
    """Every answer to a signed request carries a proof that it is ours, for phones that deliver over the plain LAN address."""
    response = await call_next(request)
    if asked := getattr(request.state, "asked", None):
        body = b"".join([x async for x in response.body_iterator])
        headers = {k: v for k, v in response.headers.items() if k != "content-length"}
        response = Response(body, response.status_code, headers | {"X-BC-Answer": mac(*asked, response.status_code, body)})
    return response


def fresh(when: str) -> None:
    if abs(time.time() * 1000 - int(when)) > 600_000:
        raise HTTPException(401, "The phone's clock is more than 10 minutes off")


def reply(d: dict, purpose: str, ident: str, when: str, value) -> Response:
    """Answer so that only this phone can read it, also when Cloudflare sits in between."""
    data = crypto.seal(crypto.pack(json.dumps(value).encode()), bytes(d["seal_key"]),
                       crypto.info(f"re:{purpose}", d["id"], ident, when))
    return Response(data, media_type="application/octet-stream")


# Batches ---------------------------------------------------------------------


async def take(d: dict, ident: str, when: str, body: bytes, route: str, live: bool) -> dict:
    """Open one batch, store it and return its receipt. The same batch twice gives the same receipt."""
    try:
        batch = uuid.UUID(ident)
    except ValueError as e:
        raise HTTPException(400, "The batch id is not a UUID") from e
    if old := await db.row("SELECT receipt FROM batches WHERE device=%s AND id=%s", d["id"], batch):
        return old["receipt"]
    purpose = "live" if live else "batch"
    try:
        plain = crypto.gunzip(
            crypto.unseal(body, crypto.private_key("ingest.key"), crypto.info(purpose, d["id"], ident, when))
        )
    except crypto.BadEnvelope as e:
        raise HTTPException(400, f"The batch {e}") from e
    lines = []
    for line in plain.splitlines():
        if line.strip():
            try:
                lines.append(records.read(line))
            except ValueError:
                lines.append(None)
    if len(lines) > MAX_LINES:
        raise HTTPException(413, f"A batch holds at most {MAX_LINES} records")
    if not lines:  # a sign of life on the live copy
        await db.run("UPDATE devices SET last_seen=now(), last_route=%s WHERE id=%s", route, d["id"])
        return {"batch": ident, "stored": 0, "duplicate": 0, "refused": 0, "records": []}
    if live:
        scans, lines = [x for x in lines if isinstance(x, dict) and x.get("kind") == "scan"], [x for x in lines if not (isinstance(x, dict) and x.get("kind") == "scan")]
        for x in scans[-10:]:
            await show(d["id"], x)
        if not lines:
            return {"batch": ident, "stored": 0, "duplicate": 0, "refused": 0, "records": []}
    receipts, new = await records.store(lines, d["id"])
    n = {k: sum(r["is"] == k for r in receipts) for k in ("stored", "duplicate", "refused")}
    receipt = {"batch": ident, **n, "records": receipts}
    async with db.pool.connection() as c:
        await c.execute(
            "INSERT INTO batches (device,id,route,live,bytes,stored,duplicates,refused,receipt) "
            "VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s) ON CONFLICT DO NOTHING",
            (d["id"], batch, route, live, len(body), n["stored"], n["duplicate"], n["refused"], Jsonb(receipt)),
        )
        await c.execute("UPDATE devices SET last_seen=now(), last_route=%s WHERE id=%s", (route, d["id"]))
    if new:
        shown = [
            {"id": str(r["id"]), "kind": r["kind"], "at": int(r["at"].timestamp() * 1000), "app": r["app"],
             "host": r["host"], "session": str(r["session"]) if r["session"] else None, "body": r["body"]}
            for r in new if r["kind"] in ("flow", "http", "app.use", "session", "event", "alert", "finding")
        ][-200:]
        await db.redis.publish(
            "live", json.dumps({"type": "records", "device": d["id"], "stored": n["stored"], "live": live,
                                "kinds": sorted({r["kind"] for r in new}), "records": shown}))
    return receipt


async def show(device: str, x: dict) -> None:
    """What a running scan hears right now. Shown on open pages and forgotten after 30 seconds, never stored."""
    tool, at, body, place = x.get("tool"), x.get("at"), x.get("body"), x.get("place")
    if not isinstance(tool, str) or not re.fullmatch(r"[a-z]{2,12}", tool) or tool == "bluetooth" or not isinstance(body, dict):
        return
    if isinstance(at, bool) or not isinstance(at, int | float) or abs(time.time() * 1000 - at) > 60_000:
        return
    if len(json.dumps(x)) > (262_144 if tool == "ble" else 65_536):  # a busy street has hundreds of devices, each with its bytes
        return
    try:
        at_place = {"lat": float(place["lat"]), "lon": float(place["lon"]), "rounded_m": place.get("rounded_m")} if isinstance(place, dict) else None
    except (KeyError, TypeError, ValueError):
        at_place = None
    text = json.dumps({"type": "scan", "device": device, "tool": tool, "at": int(at), "place": at_place, "ended": x.get("ended") is True, "body": body})
    if x.get("ended") is True:
        await db.redis.delete(f"scan:{device}:{tool}")
    else:
        await db.redis.set(f"scan:{device}:{tool}", text, ex=30)
    await db.redis.publish("live", text)


@app.post("/ingest/v1/batches")
async def batches(request: Request):
    await known(request)
    body = await body_of(request, MAX_BATCH)
    d, ident, when = await signed(request, "batch", body)
    return await take(d, ident, when, body, route_of(request), live=False)


@app.websocket("/ingest/v1/live")
async def live(ws: WebSocket):
    """Each message: 2 bytes of header length, a JSON header {id,time,sig}, then an envelope like any other batch.

    The connection itself is signed like a GET request with the purpose `live`.
    """
    route = route_of(ws)
    device = ws.headers.get("x-bc-device", "")
    try:
        _, _, opened = await signed(ws, "live", b"")
        fresh(opened)
    except HTTPException as e:
        await ws.close(4401, e.detail)
        return
    await ws.accept()
    prove = ws.headers.get("x-bc-mac") == "1"
    await db.redis.set(f"live:{device}", "1", ex=30)
    await db.redis.publish("live", json.dumps({"type": "device", "device": device, "live": True}))
    try:
        while True:
            data = await asyncio.wait_for(ws.receive_bytes(), 120)
            try:
                n = int.from_bytes(data[:2], "big")
                head, body = json.loads(data[2:2 + n]), data[2 + n:]
                ident, when, sig = str(head["id"]), str(head["time"]), crypto.unb64(head["sig"])
                if len(body) > MAX_BATCH:
                    raise HTTPException(413, "Too large")
                d = await device_row(device)  # removed while connected
                crypto.verify(d["sign_key"], sig, crypto.signed_text("live", device, ident, when, body))
                r = await take(d, ident, when, body, route, live=True)
                await db.redis.set(f"live:{device}", "1", ex=30)
                text = json.dumps({"id": ident, "stored": r["stored"], "duplicate": r["duplicate"],
                                   "refused": [x for x in r["records"] if x["is"] == "refused"]})
                await ws.send_text(f"{mac(d, 'live', ident, when, 200, text.encode())}.{text}" if prove else text)
            except HTTPException as e:
                await ws.send_json({"error": e.detail})
                if e.status_code in (401, 409):
                    break
            except (KeyError, ValueError, TypeError, crypto.BadEnvelope):
                await ws.send_json({"error": "The message could not be read"})
                break
    except (WebSocketDisconnect, TimeoutError, RuntimeError):
        pass
    finally:
        await db.redis.delete(f"live:{device}")
        await db.redis.publish("live", json.dumps({"type": "device", "device": device, "live": False}))
    try:
        await ws.close()
    except (RuntimeError, WebSocketDisconnect):
        pass


# Whole packets ---------------------------------------------------------------

pulse = packet_store.Pulse()


def open_packets(d: dict, data: bytes) -> tuple[str, str, packet_store.Message | str | None]:
    """One message of the packet stream: its id, its time, and what it holds. None for a sign of life, a text for what is
    wrong with it. Runs in a thread."""
    n = int.from_bytes(data[:2], "big")
    head, body = json.loads(data[2:2 + n]), data[2 + n:]
    ident, when, sig = str(head["id"]), str(head["time"]), crypto.unb64(head["sig"])
    crypto.verify(d["sign_key"], sig, crypto.signed_text("packets", d["id"], ident, when, body))
    try:
        if len(body) > packet_store.MAX_BODY:
            raise ValueError("it is too large")
        plain = crypto.gunzip(crypto.unseal(body, crypto.private_key("ingest.key"), crypto.info("packets", d["id"], ident, when)), packet_store.MAX_PLAIN)
        return ident, when, packet_store.unpack(plain, d["id"]) if plain else None
    except (ValueError, crypto.BadEnvelope) as e:
        return ident, when, f"The message was not stored: {e}"


@app.websocket("/ingest/v1/packets")
async def packets(ws: WebSocket):
    """Framed like the live copy. What waits is written together, so one fsync serves up to 8 messages."""
    try:
        d, _, opened = await signed(ws, "packets", b"")
        fresh(opened)
    except HTTPException as e:
        await ws.close(4401, e.detail)
        return
    await ws.accept()
    prove, waiting = ws.headers.get("x-bc-mac") == "1", asyncio.Queue(8)

    async def hear():
        try:
            while True:
                await waiting.put(await asyncio.wait_for(ws.receive_bytes(), 120))
        except (WebSocketDisconnect, TimeoutError, RuntimeError, KeyError):
            await waiting.put(None)  # what came before is still stored

    async def answer(v: dict, ident: str = "", when: str = ""):
        text = json.dumps(v)
        try:
            await ws.send_text(f"{mac(d, 'packets', ident, when, 200, text.encode())}.{text}" if prove and ident else text)
        except (RuntimeError, WebSocketDisconnect):
            pass

    hearing, told = asyncio.create_task(hear()), 0.0
    try:
        last = False
        while not last:
            batch = [await waiting.get()]
            while not waiting.empty():
                batch.append(waiting.get_nowait())
            if last := batch[-1] is None:
                batch.pop()
            d = await device_row(d["id"])  # removed while connected
            if time.monotonic() - told > 10:
                told = time.monotonic()
                await db.run("UPDATE devices SET last_seen=now(), last_route=%s WHERE id=%s", route_of(ws), d["id"])
            got = [await asyncio.to_thread(open_packets, d, x) for x in batch]
            for run, group in itertools.groupby(got, key=lambda x: getattr(x[2], "run", None)):
                group = list(group)
                if run is None:
                    for ident, when, wrong in group:
                        await answer({"id": ident} | ({"error": wrong} if wrong else {}), ident, when)
                    continue
                have, moved = await packet_store.store(d["id"], [m for _, _, m in group])
                pulse.add(d["id"], moved)
                await packet_store.tidy_soon(sum(len(c["data"]) for _, _, m in group for c in m.chunks))
                full = {"full": True} if await db.redis.exists("packets:full") else {}
                for ident, when, _ in group:
                    await answer({"id": ident, "run": run, "have": have, **full}, ident, when)
    except HTTPException as e:
        await answer({"error": e.detail})
    except OSError:
        log.exception("packets")
        await answer({"error": "The server could not write to its disk. Keep the packets and try again later."})
    except (KeyError, ValueError, TypeError, AttributeError, crypto.BadEnvelope) as e:
        await answer({"error": f"The message could not be read: {e}"})
    finally:
        hearing.cancel()
    try:
        await ws.close()
    except (RuntimeError, WebSocketDisconnect):
        pass


@app.get("/ingest/v1/packets/{run}")
async def packets_have(run: str, request: Request):
    """Where a run goes on. Everything up to `have` is on disk."""
    d, _, when = await signed(request, f"packets:{run}", b"")
    fresh(when)
    try:
        return {"have": await packet_store.reached(d["id"], uuid.UUID(run))}
    except ValueError as e:
        raise HTTPException(400, "The run is not a UUID") from e


# Files -----------------------------------------------------------------------


def sha_path(sha: str):
    path = config.file_path(sha)
    if not path:
        raise HTTPException(400, "Not a SHA-256")
    return path


@app.get("/ingest/v1/files/{sha}")
async def missing(sha: str, request: Request):
    sha_path(sha)
    await signed(request, f"file:{sha}", b"")
    f = await db.row("SELECT * FROM files WHERE sha=%s", sha)
    if not f:
        return {"known": False, "complete": False, "missing": []}
    return {"known": True, "complete": f["complete"], "missing": [i for i in range(f["parts"]) if i not in f["have"]]
            if not f["complete"] else []}


@app.put("/ingest/v1/files/{sha}/{part}")
async def put_part(sha: str, part: int, size: int, parts: int, request: Request):
    """One encrypted part of at most 8 MB. The last one triggers the check against the name."""
    path = sha_path(sha)
    await known(request)
    body = await body_of(request, PART + 1024)
    d, ident, when = await signed(request, f"part:{sha}:{part}", body)
    if route_of(request) == "tunnel" and not await db.setting("files_through_tunnel", False):
        raise HTTPException(403, "Files are accepted on your own network only")
    if not (0 < parts <= MAX_PARTS and 0 <= part < parts and (parts - 1) * PART < size <= parts * PART):
        raise HTTPException(400, "The size and the number of parts do not fit")
    try:
        plain = crypto.unseal(body, crypto.private_key("ingest.key"),
                              crypto.info(f"part:{sha}:{part}", d["id"], ident, when))
    except crypto.BadEnvelope as e:
        raise HTTPException(400, f"The part {e}") from e
    want = PART if part < parts - 1 else size - PART * (parts - 1)
    if len(plain) != want:
        raise HTTPException(400, "The part has the wrong size")
    async with db.pool.connection() as c:
        await c.execute("INSERT INTO files (sha,device,size,parts) VALUES (%s,%s,%s,%s) ON CONFLICT DO NOTHING",
                        (sha, d["id"], size, parts))
        f = await (await c.execute("SELECT * FROM files WHERE sha=%s FOR UPDATE", (sha,))).fetchone()
        if f["complete"]:
            return {"complete": True, "missing": []}
        if f["size"] != size or f["parts"] != parts:
            raise HTTPException(409, "An upload with another size has started under this name")
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp = path.with_suffix(".part")
        await asyncio.to_thread(_write_at, tmp, part * PART, plain)
        have = sorted({*f["have"], part})
        done = len(have) == parts
        if done and await asyncio.to_thread(_sha, tmp) != sha:
            tmp.unlink(missing_ok=True)
            await c.execute("DELETE FROM files WHERE sha=%s", (sha,))
            bad = True
        else:
            bad = False
            if done:
                await asyncio.to_thread(config.settle, tmp, path)
            await c.execute("UPDATE files SET have=%s, complete=%s WHERE sha=%s", (have, done, sha))
    if bad:
        raise HTTPException(422, "The file does not match its name. Send it again.")
    return {"complete": done, "missing": [i for i in range(parts) if i not in have]}


def _write_at(path, offset: int, data: bytes) -> None:
    with open(path, "r+b" if path.exists() else "w+b") as f:
        f.seek(offset)
        f.write(data)
        f.flush()
        os.fsync(f.fileno())  # the phone won't send this part again


def _sha(path) -> str:
    with open(path, "rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


# What a phone may ask for ------------------------------------------------------


@app.get("/ingest/v1/sessions")
async def sessions(request: Request):
    """What became of this phone's capture sequences."""
    d, ident, when = await signed(request, "sessions", b"")
    fresh(when)
    found = await db.rows(
        """SELECT r.id, a.state, (SELECT count(*) FROM findings f WHERE f.run=a.id) AS findings
           FROM records r LEFT JOIN LATERAL (SELECT id,state FROM ai_runs WHERE source->>'session'=r.id::text
             ORDER BY at DESC LIMIT 1) a ON true
           WHERE r.kind='session' AND r.device=%s ORDER BY r.at DESC LIMIT 50""", d["id"])
    names = {None: "received", "building": "received", "waiting": "waiting_for_you", "needs_you": "waiting_for_you",
             "queued": "analysing", "running": "analysing", "finished": "finished", "failed": "failed",
             "stopped": "stopped"}
    return reply(d, "sessions", ident, when, [
        {"session": str(r["id"]), "state": names[r["state"]], "findings": r["findings"]} for r in found])


@app.get("/ingest/v1/tags")
async def tags(request: Request):
    """The NFC library, when the owner opens it on the phone."""
    d, ident, when = await signed(request, "tags", b"")
    fresh(when)
    found = await db.rows("SELECT * FROM tags ORDER BY changed DESC LIMIT 500")
    return reply(d, "tags", ident, when, [
        {"id": str(t["id"]), "name": t["name"], "type": t["type"], "rev": t["rev"], "lock": t["lock"],
         "written": t["written"], "ndef": crypto.base64.b64encode(crypto.unbox(bytes(t["ndef"]))).decode(),
         "changed": int(t["changed"].timestamp() * 1000)} for t in found])


@app.get("/ingest/v1/approvals")
async def approvals(request: Request):
    """A new browser that wants to sign in, with three numbers. The owner picks the one on the browser's screen."""
    d, ident, when = await signed(request, "approvals", b"")
    fresh(when)
    out = []
    async for key in db.redis.scan_iter("approve:*"):
        a = json.loads(await db.redis.get(key) or "null")
        if a and a["state"] == "waiting":
            out.append({"id": a["id"], "browser": a["name"], "address": a["address"],
                        "route": "lab" if a["route"] == "lan" else a["route"],  # the app shows `lab` as the home network
                        "at": a["at"], "numbers": a["numbers"]})
    return reply(d, "approvals", ident, when, out)


@app.get("/ingest/v1/server")
async def server(request: Request):
    """Where a paired phone finds this server at home, and what it accepts."""
    d, ident, when = await signed(request, "server", b"")
    fresh(when)
    return reply(d, "server", ident, when, {"lan": await db.setting("lan_address"), "takes": TAKES})


@app.post("/ingest/v1/approvals/{ident2}")
async def approve(ident2: str, request: Request):
    """The body is JSON {"number": 42} to approve, or {"number": null} to refuse. One try."""
    body = await body_of(request, 1000)
    d, _, when = await signed(request, f"approve:{ident2}", body)
    fresh(when)
    if not d["approves"]:
        raise HTTPException(403, "This device may not approve sign-ins")
    a = json.loads(await db.redis.getdel(f"approve:{ident2}") or "null")
    if not a or a["state"] != "waiting":
        raise HTTPException(404, "This sign-in is no longer waiting")
    try:
        number = json.loads(body).get("number")
    except (ValueError, AttributeError) as e:
        raise HTTPException(400, "Not JSON") from e
    a["state"] = "approved" if number == a["number"] else "refused"
    a["by"] = d["name"]
    await db.redis.set(f"approve:{ident2}", json.dumps(a), ex=120)
    await db.audit(d["name"], f"New browser {a['state']}", browser=a["name"])
    return {"state": a["state"]}
