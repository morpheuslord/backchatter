"""The interface's side of AI analysis: providers, packs and runs. The models themselves run in the ai container."""

import json
import uuid
from typing import Literal

from fastapi import APIRouter, Depends, HTTPException, Request
from psycopg.types.json import Jsonb
from pydantic import BaseModel, Field

from . import config, crypto, db, links
from .auth import contents_key, domain_only, proved, signed_in
from .cleaning import Cleaner

router = APIRouter(prefix="/api/ai")
MAX_RECORDS = 5000
CONTENTS = 4000


@router.get("/providers")
async def providers():
    found = await db.rows(
        """SELECT p.id, p.enabled, p.key IS NOT NULL AS has_key, p.last4, p.model, p.monthly_cap, p.checked, p.note,
             coalesce((SELECT sum(cost) FROM ai_runs r WHERE r.provider=p.id AND r.at>=date_trunc('month',now())),0) AS spent
           FROM ai_providers p ORDER BY array_position(ARRAY['ollama','claude','openai','gemini'], p.id)""")
    for p in found:
        p["models"] = json.loads(await db.redis.get(f"models:{p['id']}") or "[]")
        p["address"] = config.OLLAMA_URL if p["id"] == "ollama" else None
    return {"providers": found, "ready": bool(await db.setting("ai_key")), "on": bool(await db.redis.exists("ai:on"))}


class ProviderIn(BaseModel):
    key: str | None = Field(None, max_length=400)
    remove_key: bool = False
    enabled: bool | None = None
    model: str | None = Field(None, max_length=100)
    monthly_cap: float | None = Field(None, ge=0, le=10_000)


@router.put("/providers/{ident}", dependencies=[Depends(domain_only)])
async def change_provider(ident: Literal["ollama", "claude", "openai", "gemini"], p: ProviderIn, b=Depends(proved)):
    """Keys are encrypted to the AI worker's key here. This service can't read them back."""
    if p.key:
        public = await db.setting("ai_key")
        if not public:
            raise HTTPException(503, "The AI worker has not started yet")
        key = p.key.strip()
        await db.run("UPDATE ai_providers SET key=%s, last4=%s, checked=null, note=null, enabled=true WHERE id=%s",
                     crypto.seal(key.encode(), crypto.unb64(public), f"backchatter/1 key {ident}"), key[-4:], ident)
    if p.remove_key:
        await db.run("UPDATE ai_providers SET key=null, last4=null, enabled=false, checked=null, note=null WHERE id=%s", ident)
    for col in ("enabled", "model", "monthly_cap"):
        if (v := getattr(p, col)) is not None:
            await db.run(f"UPDATE ai_providers SET {col}=%s WHERE id=%s", v, ident)
    await db.redis.publish("ai", "providers")
    await db.audit(b["name"], "Changed an AI provider", provider=ident, key="added" if p.key else "removed" if p.remove_key else "unchanged")
    return {"ok": True}


@router.post("/providers/check")
async def check_providers(b=Depends(signed_in)):
    await db.redis.publish("ai", "providers")
    return {"ok": True}


# Packs -------------------------------------------------------------------------------


class Source(BaseModel):
    session: uuid.UUID | None = None
    app: str | None = None
    collection: uuid.UUID | None = None
    device: str | None = None
    days: int = Field(7, ge=1, le=365)


class RunIn(BaseModel):
    question: str = Field(min_length=3, max_length=2000)
    source: Source
    provider: Literal["ollama", "claude", "openai", "gemini"] = "ollama"
    model: str | None = Field(None, max_length=100)
    cap: float = Field(1, gt=0, le=1000)
    contents: bool = False


async def build(run: uuid.UUID, src: dict, key=None) -> tuple[int, int]:
    """Copy the chosen records into a fixed pack and clean it. Runs never see anything else."""
    from .api import open_contents

    w, a = [], []
    # Which networks the phone joined, and what ran over which, stays out of every pack.
    if src.get("session"):
        w, a = ["(session=%s OR id=%s)"], [src["session"], src["session"]]
    elif src.get("collection"):
        w, a = ["id::text IN (SELECT ref FROM collection_items WHERE collection=%s AND ref_kind='record')"], [src["collection"]]
    else:
        w, a = ["at > now() - make_interval(days=>%s)"], [int(src.get("days") or 7)]
        if src.get("app"):
            w.append("(app=%s OR kind IN ('event','alert'))")
            a.append(src["app"])
    if src.get("device"):
        w.append("device=%s")
        a.append(src["device"])
    w.append(f"kind<>'{links.KIND}'")
    found = await db.rows(f"SELECT * FROM records WHERE {' AND '.join(w)} ORDER BY at DESC LIMIT %s", *a, MAX_RECORDS)
    found.reverse()
    cleaner = await Cleaner.load()
    size = 0
    async with db.pool.connection() as c:
        await c.execute("DELETE FROM ai_pack WHERE run=%s", (run,))
        for n, r in enumerate(found, 1):
            line = {k: v for k, v in r["body"].items() if k not in ("ndef", "raw", "steps", "link")} | {"host": r["host"], "app": r["app"]}
            if r["sealed"]:
                x = await open_contents(r, key)
                line["contents"] = json.dumps(x, ensure_ascii=False)[:CONTENTS] if x else "locked, not in this pack"
            await cleaner.prepare(line)
            line = {k: v for k, v in cleaner.value(line).items() if v is not None}
            size += len(json.dumps(line))
            await c.execute("INSERT INTO ai_pack (run,n,record,kind,at,app,host,line) VALUES (%s,%s,%s,%s,%s,%s,%s,%s)",
                            (run, n, r["id"], r["kind"], r["at"], r["app"], r["host"], Jsonb(line)))
        await c.execute("UPDATE ai_runs SET records=%s, bytes=%s, state=%s, why=%s WHERE id=%s",
                        (len(found), size, "waiting" if found else "failed", None if found else "Nothing is stored for this choice", run))
    return len(found), size


@router.get("/runs")
async def runs():
    return await db.rows("SELECT r.*, (SELECT count(*) FROM findings f WHERE f.run=r.id) AS findings FROM ai_runs r ORDER BY at DESC LIMIT 100")


@router.post("/runs")
async def new_run(r: RunIn, request: Request, b=Depends(signed_in)):
    p = await db.row("SELECT * FROM ai_providers WHERE id=%s", r.provider)
    model = r.model or p["model"]
    if not model:
        raise HTTPException(409, "Choose a model for this provider first")
    key = await contents_key(b, request) if r.contents else None
    if r.contents and key is None:
        raise HTTPException(409, "Unlock the decrypted contents first")
    run = await db.row("INSERT INTO ai_runs (question,source,provider,model,cap) VALUES (%s,%s,%s,%s,%s) RETURNING id", r.question,
                       Jsonb(r.source.model_dump(mode="json", exclude_none=True) | {"contents": r.contents}), r.provider, model, r.cap)
    n, size = await build(run["id"], r.source.model_dump(mode="json"), key)
    return {"id": run["id"], "records": n, "bytes": size}


@router.get("/runs/{ident}")
async def one_run(ident: uuid.UUID):
    r = await db.row("SELECT * FROM ai_runs WHERE id=%s", ident)
    if not r:
        raise HTTPException(404, "No such run")
    return {**r, "steps": await db.rows("SELECT * FROM ai_steps WHERE run=%s ORDER BY n", ident),
            "findings": await db.rows("SELECT * FROM findings WHERE run=%s ORDER BY at", ident)}


@router.get("/runs/{ident}/pack")
async def pack(ident: uuid.UUID, q: str = "", skip: int = 0):
    """Everything the model could see, to look through before starting."""
    w, a = "run=%s", [ident]
    if q:
        w += " AND position(lower(%s) IN lower(line::text))>0"
        a.append(q)
    return {"matching": (await db.row(f"SELECT count(*) AS n FROM ai_pack WHERE {w}", *a))["n"],
            "records": await db.rows(f"SELECT n,record,kind,at,line FROM ai_pack WHERE {w} ORDER BY n OFFSET %s LIMIT 50", *a, max(0, skip))}


@router.post("/runs/{ident}/start")
async def start(ident: uuid.UUID, b=Depends(signed_in)):
    r = await db.row("SELECT * FROM ai_runs WHERE id=%s", ident)
    if not r or r["state"] != "waiting":
        raise HTTPException(409, "This run is not waiting")
    if r["provider"] != "ollama":
        await proved(b)  # the pack leaves the lab
    p = await db.row("SELECT enabled FROM ai_providers WHERE id=%s", r["provider"])
    if not p["enabled"]:
        raise HTTPException(409, "This provider is turned off")
    await db.run("UPDATE ai_runs SET state='queued' WHERE id=%s", ident)
    await db.redis.publish("ai", "run")
    await db.audit(b["name"], "Started an analysis", provider=r["provider"], model=r["model"], records=r["records"])
    return {"ok": True}


@router.post("/runs/{ident}/stop")
async def stop(ident: uuid.UUID):
    await db.run("UPDATE ai_runs SET state='stopped', ended=now() WHERE id=%s AND state IN ('waiting','queued','running','needs_you')", ident)
    return {"ok": True}
