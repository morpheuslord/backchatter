"""Radio workbench: translate recordings, edit copies, save decoders. There is no way to transmit anything."""

import asyncio
import csv
import hashlib
import io
import json
import os
import sys
import uuid

from fastapi import APIRouter, HTTPException, Response
from psycopg.types.json import Jsonb
from pydantic import BaseModel, Field

from . import config, db

router = APIRouter(prefix="/api/radio")


async def decode(*args, ask=None) -> dict:
    """Run the decoder process with an empty environment."""
    p = await asyncio.create_subprocess_exec(
        sys.executable, "-m", "backchatter.decode", *map(str, args), stdin=asyncio.subprocess.PIPE,
        stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.DEVNULL,
        env={"PATH": "/usr/bin:/bin", "PYTHONPATH": os.pathsep.join(sys.path), "OPENBLAS_NUM_THREADS": "1"})
    try:
        out, _ = await asyncio.wait_for(p.communicate(json.dumps(ask).encode() if ask else b""), 30)
        return json.loads(out)
    except TimeoutError:
        p.kill()
        await p.wait()
        raise HTTPException(422, "This recording takes too long to read") from None
    except ValueError as e:
        raise HTTPException(422, "This recording could not be read") from e


async def source(sha: str) -> tuple[dict, str, float, str]:
    """A stored file, its format and sample rate, and where it lives."""
    f = await db.row("SELECT * FROM files WHERE sha=%s AND complete", sha)
    if not f:
        raise HTTPException(404, "This recording has not arrived")
    r = await db.row("SELECT r.body FROM record_files x JOIN records r ON r.id=x.record WHERE x.sha=%s AND r.kind='capture' LIMIT 1",
                     f["parent"] or sha)
    body = r["body"] if r else {}
    return f, str(body.get("format") or "pcap"), float(body.get("rate") or 250_000), str(config.FILES / sha[:2] / sha)


@router.get("")
async def recordings(device: str | None = None):
    d, a = ("AND r.device=%s", [device]) if device else ("", [])
    return await db.rows(
        f"""SELECT r.id, r.at, r.device, r.body, (SELECT json_agg(json_build_object('sha',f.sha,'size',f.size,'complete',f.complete,
              'parent',f.parent,'note',f.note,'at',f.at) ORDER BY f.parent NULLS FIRST, f.at) FROM files f WHERE f.sha IN
              (SELECT sha FROM record_files WHERE record=r.id) OR f.parent IN (SELECT sha FROM record_files WHERE record=r.id)) AS files
            FROM records r WHERE r.kind='capture' {d} ORDER BY r.at DESC LIMIT 500""", *a)


@router.get("/files/{sha}")
async def translate(sha: str):
    f, form, rate, path = await source(sha)
    out = await decode("summary", path, form, rate)
    if out.get("kind") == "radio":
        for m in out["messages"]:
            m["fits"] = await fitting(m["bits"])
    return {**out, "sha": sha, "parent": f["parent"], "note": f["note"]}


@router.get("/files/{sha}/frames/{i}")
async def frame(sha: str, i: int):
    _, form, _, path = await source(sha)
    return await decode("frame", path, form, i)


class Edit(BaseModel):
    frame: int = 0
    field: str
    value: str | int | float


@router.post("/files/{sha}/edit")
async def edit(sha: str, e: Edit):
    """Writes a changed copy. The original file is never touched."""
    f, form, _, path = await source(sha)
    tmp = config.FILES / f".edit-{uuid.uuid4().hex}"
    try:
        out = await decode("edit", path, form, e.frame, tmp, ask={"field": e.field, "value": e.value})
        if out.get("error"):
            raise HTTPException(422, out["error"])
        data = await asyncio.to_thread(tmp.read_bytes)
        new = hashlib.sha256(data).hexdigest()
        to = config.FILES / new[:2] / new
        to.parent.mkdir(parents=True, exist_ok=True)
        if not to.exists():
            await asyncio.to_thread(config.settle, tmp, to)
    finally:
        tmp.unlink(missing_ok=True)
    if new != sha:
        await db.run("INSERT INTO files (sha,device,size,parts,have,complete,parent,note) VALUES (%s,%s,%s,1,'{0}',true,%s,%s) "
                     "ON CONFLICT DO NOTHING", new, f["device"], len(data), f["parent"] or sha, f"{e.field}: {e.value}"[:200])
    return {"sha": new}


@router.get("/files/{sha}/csv")
async def as_csv(sha: str):
    _, form, rate, path = await source(sha)
    out = await decode("summary", path, form, rate)
    if out.get("error"):
        raise HTTPException(422, out["error"])
    s = io.StringIO()
    rows = out.get("frames") or out.get("fields") or [{k: m[k] for k in ("at", "times", "bits")} for m in out.get("messages", [])]
    if rows:
        w = csv.DictWriter(s, [k for k in rows[0] if k not in ("edit", "length_at")], extrasaction="ignore")
        w.writeheader()
        # A leading = + - @ would run as a formula in a spreadsheet.
        w.writerows({k: f"'{v}" if isinstance(v, str) and v[:1] in "=+-@" else v for k, v in r.items()} for r in rows)
    return Response(s.getvalue(), media_type="text/csv", headers={"Content-Disposition": f'attachment; filename="{sha[:12]}.csv"'})


# Your own decoders -------------------------------------------------------------------


class Piece(BaseModel):
    name: str = Field(max_length=60)
    start: int = Field(ge=0, le=4096)
    length: int = Field(ge=1, le=256)
    read: str = Field("Number", pattern="^(Number|Signed|Hex|Text)$")
    times: float = 1
    add: float = 0
    unit: str = Field("", max_length=20)
    equals: str | None = Field(None, max_length=80)  # when set, the decoder fits only messages with this value


class DecoderIn(BaseModel):
    name: str = Field(min_length=1, max_length=80)
    bits: int = Field(ge=1, le=4096)
    fields: list[Piece] = Field(max_length=60)


def read(bits: str, p: dict):
    part = bits[p["start"]:p["start"] + p["length"]]
    if len(part) < p["length"]:
        return None
    n = int(part, 2)
    if p["read"] == "Hex":
        return f"0x{n:x}"
    if p["read"] == "Text":
        return "".join(chr(int(part[i:i + 8], 2)) for i in range(0, len(part) // 8 * 8, 8))
    if p["read"] == "Signed" and part[0] == "1":
        n -= 1 << len(part)
    v = round(n * p["times"] + p.get("add", 0), 4)
    return int(v) if v == int(v) else v


def run_decoder(d: dict, bits: str) -> list[dict] | None:
    if len(bits) != d["bits"]:
        return None
    out = []
    for p in d["fields"]:
        v = read(bits, p)
        if p.get("equals") not in (None, "") and str(v) != p["equals"]:
            return None
        out.append({"name": p["name"], "value": v, "unit": p["unit"], "start": p["start"], "length": p["length"]})
    return out


async def fitting(bits: str) -> list[dict]:
    found = await db.rows("SELECT id,name,fields FROM decoders ORDER BY at DESC")
    return [{"id": str(d["id"]), "name": d["name"], "values": v} for d in found if (v := run_decoder(d["fields"], bits)) is not None]


@router.get("/decoders")
async def decoders():
    return await db.rows("SELECT * FROM decoders ORDER BY at DESC")


@router.post("/decoders")
async def save_decoder(d: DecoderIn):
    return await db.row("INSERT INTO decoders (name,fields) VALUES (%s,%s) RETURNING id", d.name,
                        Jsonb({"bits": d.bits, "fields": [p.model_dump() for p in d.fields]}))


@router.delete("/decoders/{ident}")
async def remove_decoder(ident: uuid.UUID):
    await db.run("DELETE FROM decoders WHERE id=%s", ident)
    return {"ok": True}
