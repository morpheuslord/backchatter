"""Checks each record, cleans it and stores it."""

import base64
import json
import logging
import re
import uuid
from datetime import UTC, datetime, timedelta

import psycopg
from psycopg.types.json import Jsonb

from . import ble, crypto, db, links, taps
from .cleaning import Cleaner

KINDS = {
    "app", "app.change", "app.use", "finding", "cert", "server", "flow", "http", "tower.seen", "tower.alert",
    "sat.seen", "sat.fix", "sat.alert", "wifi.seen", "wifi.alert", "nfc.read", "nfc.reader", "nfc.tag", "capture",
    "board.job", "event", "tool.run", "alert", "session", ble.KIND, links.KIND,
}
CHANGING = {"session", "finding", "app", "nfc.tag", links.KIND}
LABELS = {"location", "personal", "contents", "stranger"}
MAX_BODY = 256 * 1024
MAX_SEALED = 8 * 1024 * 1024


# What the pages add up or compare, and the range it can really have
NUMBERS = {"wifi.seen": {"dbm": (-200, 100), "channel": (0, 1000)}, "tower.seen": {"dbm": (-200, 100), "ta": (0, 9999)},
           "flow": dict.fromkeys(("in", "out", "ms"), (0, 2**53)), "http": {**dict.fromkeys(("in", "out", "ms"), (0, 2**53)), "status": (0, 999)}}
log = logging.getLogger("records")


class Refused(Exception):
    pass


class Late(Refused):
    """Refused, but nothing the owner has to look at."""


def _whole(text: str) -> int:
    if len(text) > 17 or abs(int(text)) > 2**53:  # beyond this, browsers can't hold it either
        raise ValueError("a number is too large")
    return int(text)


def _finite(text: str) -> float:
    n = float(text)
    if not abs(n) <= 2**53:  # also NaN, Infinity and 1e999, which aren't JSON and would break every page that reads them
        raise ValueError("a number is too large")
    return n


BAD = re.compile("[\x00\ud800-\udfff]")


def _clean(v, depth=0):
    """Anyone nearby can choose a Wi-Fi name, and the database takes neither NUL nor half a character. So the record stays, without them."""
    if isinstance(v, str):
        return BAD.sub("\ufffd", v) if BAD.search(v) else v
    if depth > 40:
        raise ValueError("it is nested too deeply")
    if isinstance(v, dict):
        return {_clean(k): _clean(x, depth + 1) for k, x in v.items()}
    return [_clean(x, depth + 1) for x in v] if isinstance(v, list) else v


def read(line: bytes):
    """JSON from a phone, with only numbers that every later reader can hold."""
    try:
        return _clean(json.loads(line.decode("utf-8", "replace"), parse_int=_whole, parse_float=_finite, parse_constant=_finite))
    except RecursionError as e:
        raise ValueError("it is nested too deeply") from e


def _text(v, limit=300) -> str | None:
    return str(v)[:limit] if v not in (None, "") else None


def plain(v):
    """Without zero characters and halves of a character."""
    if isinstance(v, str):
        return v.replace("\0", "").encode("utf-8", "replace").decode()
    if isinstance(v, dict):
        return {plain(k): plain(x) for k, x in v.items()}
    return [plain(x) for x in v] if isinstance(v, list) else v


def check(raw: dict, device: str) -> dict:
    """Turn one line from a phone into a row, or say why not."""
    try:
        ident = uuid.UUID((raw["kind"] == links.KIND and links.name(raw["id"], device)) or str(raw["id"]))
        kind, at, body = raw["kind"], raw["at"], raw["body"]
    except (KeyError, ValueError) as e:
        raise Refused("id, kind, at or body is missing or wrong") from e
    if not isinstance(kind, str) or kind not in KINDS:
        raise Refused("this server does not know this kind")
    if not isinstance(body, dict) or not isinstance(at, (int, float)) or isinstance(at, bool):
        raise Refused("body or time has the wrong type")
    try:
        when = datetime.fromtimestamp(at / 1000, UTC)
    except (ValueError, OverflowError, OSError) as e:
        raise Refused("the time is not a time") from e
    if when > datetime.now(UTC) + timedelta(minutes=5):
        raise Refused("the phone's clock is ahead")
    if when.year < 2015:
        raise Refused("the phone's clock is far behind")
    text = json.dumps(body)
    size = len(text)
    if size > MAX_BODY:
        raise Refused("the record is too large")
    if "\\u0000" in text or "\\ud" in text:  # a device or tag nearby picks its own name, and Postgres takes neither
        body = plain(body)
    bank = False
    try:
        if kind == ble.KIND:
            ble.check(body, when)
        elif kind == "nfc.read":
            bank = taps.check(body)
        elif kind == links.KIND:
            links.check(body)
        elif kind == "flow" and "link" in body:
            if (link := links.name(body.pop("link"), device)):
                body["link"] = link
    except ValueError as e:
        raise (Late if isinstance(e, ble.Late) else Refused)(str(e)) from e
    if bank:  # only the type and the time stay
        raw = {k: raw[k] for k in ("id", "kind", "at", "v") if k in raw}
        size = len(json.dumps(body))

    for k, (low, high) in NUMBERS.get(kind, {}).items():
        if k in body:
            n = body[k]
            if isinstance(n, str) and re.fullmatch(r"-?[0-9]{1,16}", n):
                n = int(n)
            good = isinstance(n, int | float) and not isinstance(n, bool) and low <= n <= high
            body = {**body, k: round(n)} if good else {x: v for x, v in body.items() if x != k}

    app = _text(body.get("app") if kind != "app" and kind != "app.change" else body.get("pkg"))
    host = _text(body.get("host"))
    for needed in {"flow": ["app"], "http": ["app", "host", "method"], "app": ["pkg"], "session": ["name"],
                   "finding": ["title"], "app.use": ["action"], "nfc.tag": ["name", "ndef"]}.get(kind, []):
        if body.get(needed) in (None, ""):
            raise Refused(f"{needed} is missing")

    sealed = None
    if raw.get("sealed"):
        if kind != "http":
            raise Refused("only requests can have sealed contents")
        try:
            sealed = base64.b64decode(raw["sealed"], validate=True)
        except ValueError as e:
            raise Refused("sealed contents are not base64") from e
        if len(sealed) > MAX_SEALED:
            raise Refused("the contents are too large")
    elif kind == "http" and ("req" in body or "res" in body):
        raise Refused("contents must be sealed")

    lat = lon = rounded = None
    place = raw.get("place")
    if isinstance(place, dict):
        try:
            lat, lon = float(place["lat"]), float(place["lon"])
            rounded = int(place["rounded_m"]) if place.get("rounded_m") else None
        except (KeyError, TypeError, ValueError) as e:
            raise Refused("the place is wrong") from e
        if not (-90 <= lat <= 90 and -180 <= lon <= 180) or not 0 <= (rounded or 0) < 2**31:
            raise Refused("the place is wrong")
    session = None
    if raw.get("session"):
        try:
            session = uuid.UUID(str(raw["session"]))
        except ValueError as e:
            raise Refused("the session id is wrong") from e
    files = []
    for f in raw.get("files") or []:
        sha = str(f).removeprefix("sha256:").lower()
        if len(sha) != 64 or not all(c in "0123456789abcdef" for c in sha):
            raise Refused("a file name is not a SHA-256")
        files.append(sha)
    try:
        v, rev = int(raw.get("v") or 1), int(raw.get("rev") or 0)
    except (TypeError, ValueError) as e:
        raise Refused("v or rev is not a number") from e
    if not (0 <= v < 2**31 and 0 <= rev < 2**31):
        raise Refused("v or rev is out of range")
    return {
        "id": ident, "device": device, "kind": kind, "v": v, "rev": rev, "at": when, "session": session,
        "labels": [x for x in raw.get("labels") or [] if x in LABELS], "lat": lat, "lon": lon, "rounded_m": rounded,
        "app": app, "host": host.lower() if host else None, "body": body, "sealed": sealed, "files": files,
        "bytes": size + len(sealed or b""),
    }


def words(r: dict) -> str:
    """The text search looks through. Never includes sealed contents."""
    out: list[str] = []

    def walk(v, depth=0):
        if len(out) > 60 or depth > 3:
            return
        if isinstance(v, str) and len(v) < 200:
            out.append(v)
        elif isinstance(v, dict):
            for x in v.values():
                walk(x, depth + 1)
        elif isinstance(v, list):
            for x in v[:20]:
                walk(x, depth + 1)

    walk({k: v for k, v in r["body"].items() if k not in ("ndef", "raw", "steps")})
    return " ".join(out)[:2000].lower()


FIELDS = ("id", "device", "kind", "v", "rev", "at", "session", "labels", "lat", "lon", "rounded_m", "app", "host",
          "body", "sealed", "bytes", "words")


async def store(lines: list, device: str) -> tuple[list[dict], list[dict]]:
    """Store what can be stored. Returns one receipt per line, and the rows that were new. Whatever one record does, the others go in."""
    try:
        return await _store(lines, device)
    except (psycopg.OperationalError, psycopg.InterfaceError):
        raise  # the database is away, which is no record's fault
    except (psycopg.Error, KeyError, TypeError, ValueError, AttributeError, OverflowError, RecursionError) as e:
        if len(lines) != 1:
            receipts, new = [], []
            for x in lines:
                a, b = await store([x], device)
                receipts += a
                new += b
            return receipts, new
        log.error("one record could not be stored: %s", type(e).__name__)  # without its contents
        x = lines[0] if isinstance(lines[0], dict) else {}
        why = "this server could not store it"
        ident = str(x.get("id", ""))[:64]
        await db.run("INSERT INTO refusals (device,record,kind,reason) VALUES (%s,%s,%s,%s)", device, ident, str(x.get("kind"))[:40], why)
        return [{"id": ident, "is": "refused", "why": why}], []


async def _store(lines: list, device: str) -> tuple[list[dict], list[dict]]:
    cleaner = await Cleaner.load()
    good, receipts = [], []
    for raw in lines:
        ident = str(raw.get("id", ""))[:64] if isinstance(raw, dict) else ""
        try:
            if not isinstance(raw, dict):
                raise Refused("not a JSON object")
            r = check(raw, device)
            good.append(r)
            receipts.append({"id": ident, "is": "stored"})
            r["receipt"] = receipts[-1]
        except Refused as e:
            receipts.append({"id": ident, "is": "refused", "why": str(e), "kind": str(raw.get("kind"))[:40]
                             if isinstance(raw, dict) else None})
            receipts[-1]["quiet"] = isinstance(e, Late)
    for r in good:
        if r["kind"] == "nfc.read":  # bytes, which the cleaner would read as text
            r["steps"] = r["body"].get("steps")
            r["body"] = {k: v for k, v in r["body"].items() if k != "steps"}
    await cleaner.prepare(*(r["body"] for r in good if r["kind"] != ble.KIND))
    new = []
    async with db.pool.connection() as c:
        for r in good:
            if r["kind"] == ble.KIND:
                if await ble.keep(c, r):
                    new.append(r)
                else:
                    r["receipt"]["is"] = "duplicate"
                continue
            ndef = r["body"].get("ndef") if r["kind"] == "nfc.tag" else None
            r["body"] = cleaner.value({k: v for k, v in r["body"].items() if k != "ndef" or r["kind"] != "nfc.tag"})
            if r["kind"] in ("nfc.reader", "capture", "event", "board.job") or "stranger" in r["labels"]:
                r["body"] = cleaner.macs(r["body"])
            r["words"] = words(r)
            if r.get("steps"):
                r["body"]["steps"] = r["steps"]
            values = [Jsonb(r[f]) if f == "body" else r[f] for f in FIELDS]
            conflict = (
                "DO UPDATE SET rev=excluded.rev, at=excluded.at, body=excluded.body, app=excluded.app, "
                "words=excluded.words, bytes=excluded.bytes, received=now() "
                "WHERE excluded.rev > records.rev AND excluded.device = records.device AND excluded.kind = records.kind"
                if r["kind"] in CHANGING else "DO NOTHING"
            )
            done = await c.execute(
                f"INSERT INTO records ({','.join(FIELDS)}) VALUES ({','.join(['%s'] * len(FIELDS))}) "
                f"ON CONFLICT (id) {conflict}",
                values,
            )
            if not done.rowcount:
                r["receipt"]["is"] = "duplicate"
                continue
            for sha in r["files"]:
                await c.execute("INSERT INTO record_files VALUES (%s,%s) ON CONFLICT DO NOTHING", (r["id"], sha))
            if r["kind"] == "finding":
                await _finding(c, r)
            elif r["kind"] == "nfc.tag":
                await _tag(c, r, ndef)
            new.append(r)
        for x in receipts:
            kind = x.pop("kind", None)
            if x["is"] == "refused" and not x.pop("quiet"):
                await c.execute(
                    "INSERT INTO refusals (device,record,kind,reason) VALUES (%s,%s,%s,%s)",
                    (device, x["id"], kind, x["why"]),
                )
    return receipts, new


async def _finding(c, r: dict) -> None:
    b = r["body"]
    severity = b.get("severity") if b.get("severity") in ("stop", "leak", "wait", "ok") else "wait"
    evidence = []
    for e in b.get("evidence") or []:
        try:
            evidence.append(uuid.UUID(str(e)))
        except ValueError:
            continue
    by = "ai" if b.get("by") == "ai" else "check"
    state = b.get("state") if b.get("state") in ("open", "accepted", "fixed") else "open"
    if by == "ai":
        if not evidence:
            return  # kept as a record, but not shown as a finding
        state = "suggested" if state == "open" and not b.get("kept") else state
    await c.execute(
        """INSERT INTO findings (id,device,app,target,title,detail,severity,area,state,by,model,tool,facts,next,
                                 evidence,rev,at)
           VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s)
           ON CONFLICT (id) DO UPDATE SET title=excluded.title, detail=excluded.detail, severity=excluded.severity,
             state=excluded.state, facts=excluded.facts, next=excluded.next, evidence=excluded.evidence,
             rev=excluded.rev, changed=now()
           WHERE excluded.rev > findings.rev""",
        (r["id"], r["device"], r["app"], _text(b.get("target")), _text(b["title"]), _text(b.get("detail"), 4000) or "",
         severity, _text(b.get("area")), state, by, _text(b.get("model")), _text(b.get("tool")),
         Jsonb(b["facts"] if isinstance(b.get("facts"), dict) else {}), _text(b.get("next"), 2000) or "",
         evidence, r["rev"], r["at"]),
    )


async def _tag(c, r: dict, ndef) -> None:
    b = r["body"]
    try:
        data = base64.b64decode(ndef, validate=True)
    except (ValueError, TypeError):
        return
    await c.execute(
        """INSERT INTO tags (id,name,type,ndef,lock,written,made_on,rev,changed) VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s)
           ON CONFLICT (id) DO UPDATE SET name=excluded.name, type=excluded.type, ndef=excluded.ndef,
             lock=excluded.lock, written=excluded.written, rev=excluded.rev, changed=excluded.changed
           WHERE excluded.rev > tags.rev""",
        (r["id"], _text(b["name"]), _text(b.get("type")) or "raw", crypto.box(data), bool(b.get("lock")),
         int(b.get("written") or 0), r["device"], r["rev"], r["at"]),
    )
