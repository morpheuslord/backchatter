"""Checks each record, cleans it and stores it."""

import base64
import json
import uuid
from datetime import UTC, datetime, timedelta

from psycopg.types.json import Jsonb

from . import crypto, db
from .cleaning import Cleaner

KINDS = {
    "app", "app.change", "app.use", "finding", "cert", "server", "flow", "http", "tower.seen", "tower.alert",
    "sat.seen", "sat.fix", "sat.alert", "wifi.seen", "wifi.alert", "nfc.read", "nfc.reader", "nfc.tag", "capture",
    "board.job", "event", "tool.run", "alert", "session",
}
CHANGING = {"session", "finding", "app", "nfc.tag"}
LABELS = {"location", "personal", "contents", "stranger"}
# Apps whose contents are never kept, whatever the phone sends. The phone has its own, longer list.
PRIVATE_APPS = (
    "com.google.android.apps.walletnfcrel", "com.google.android.apps.authenticator2", "com.azure.authenticator",
    "com.google.android.apps.nbu.paisa", "net.one97.paytm", "com.phonepe.app", "com.paypal.android",
    "com.agilebits.onepassword", "com.onepassword.android", "com.x8bit.bitwarden", "com.lastpass.lpandroid",
    "com.beemdevelopment.aegis", "com.authy.authy", "com.google.android.apps.healthdata",
)
PRIVATE_KINDS = {"bank", "payment", "password", "authenticator", "health"}
MAX_BODY = 256 * 1024
MAX_SEALED = 8 * 1024 * 1024


class Refused(Exception):
    pass


def _text(v, limit=300) -> str | None:
    return str(v)[:limit] if v not in (None, "") else None


def check(raw: dict, device: str) -> dict:
    """Turn one line from a phone into a row, or say why not."""
    try:
        ident = uuid.UUID(str(raw["id"]))
        kind, at, body = raw["kind"], raw["at"], raw["body"]
    except (KeyError, ValueError) as e:
        raise Refused("id, kind, at or body is missing or wrong") from e
    if isinstance(kind, str) and kind.startswith(("ble.", "bluetooth")):
        raise Refused("Bluetooth is never stored")
    if kind not in KINDS:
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
    size = len(json.dumps(body))
    if size > MAX_BODY:
        raise Refused("the record is too large")

    app = _text(body.get("app") if kind != "app" and kind != "app.change" else body.get("pkg"))
    host = _text(body.get("host"))
    if kind == "http" and (
        (app and app.startswith(PRIVATE_APPS)) or str(body.get("category", "")).lower() in PRIVATE_KINDS
    ):
        raise Refused("contents of this kind of app are never stored")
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
        if not (-90 <= lat <= 90 and -180 <= lon <= 180):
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

    walk({k: v for k, v in r["body"].items() if k not in ("ndef", "raw")})
    return " ".join(out)[:2000].lower()


FIELDS = ("id", "device", "kind", "v", "rev", "at", "session", "labels", "lat", "lon", "rounded_m", "app", "host",
          "body", "sealed", "bytes", "words")


async def store(lines: list, device: str) -> tuple[list[dict], list[dict]]:
    """Store what can be stored. Returns one receipt per line, and the rows that were new."""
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
    await cleaner.prepare(*(r["body"] for r in good))
    new = []
    async with db.pool.connection() as c:
        for r in good:
            ndef = r["body"].pop("ndef", None) if r["kind"] == "nfc.tag" else None
            r["body"] = cleaner.value(r["body"])
            if r["kind"] in ("nfc.reader", "capture", "event", "board.job") or "stranger" in r["labels"]:
                r["body"] = cleaner.macs(r["body"])
            r["words"] = words(r)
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
            if x["is"] == "refused":
                await c.execute(
                    "INSERT INTO refusals (device,record,kind,reason) VALUES (%s,%s,%s,%s)",
                    (device, x["id"], x.pop("kind", None), x["why"]),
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
