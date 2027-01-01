"""NFC tags the phone read: what is checked on arrival, and the reads for the NFC page."""

import base64
import re

from fastapi import APIRouter

from . import db

router = APIRouter(prefix="/api/nfc")
BANK = re.compile(r"payment|(bank|credit|debit)[\s_-]?card|\bemv\b", re.I)


def check(body: dict) -> bool:
    """Look at a read's new parts. True for a bank card, which keeps nothing but its type."""
    kind = str(body.get("type") or "")
    if not BANK.search(kind) and BANK.search(str(body.get("kind") or "")):
        kind = str(body["kind"])  # the app's own word for it
    if BANK.search(kind) or BANK.search(str(body.get("chip") or "")):
        kind = re.sub(r"\d[\d -]{3,}", "", kind)[:60].strip()  # in case the number came along
        body.clear()
        body["type"] = kind or "Bank card"
        return True
    for name, form in (("fields", dict), ("unknown", list), ("steps", list)):
        if body.get(name) is not None and not isinstance(body[name], form):
            raise ValueError(f"{name} has the wrong type")
    for s in body.get("steps") or []:
        if not isinstance(s, dict):
            raise ValueError("a step is not an object")
        try:
            for part in ("sent", "got"):
                base64.b64decode(s.get(part) or "", validate=True)
        except (ValueError, TypeError) as e:
            raise ValueError("a step's bytes are not base64") from e
    return False


@router.get("/reads")
async def reads(device: str | None = None):
    """Without the steps, which are long. The page opens the record of the one read it shows."""
    return await db.rows(
        f"""SELECT id, device, kind, at, body-'steps' AS body, CASE WHEN jsonb_typeof(body->'steps')='array' THEN jsonb_array_length(body->'steps') ELSE 0 END AS steps
            FROM records WHERE kind IN ('nfc.read','nfc.reader') {'AND device=%s' if device else ''} ORDER BY at DESC, id DESC LIMIT 1000""",
        *([device] if device else []))
