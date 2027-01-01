"""Browsing history and apps opened, worked out from connections."""

from datetime import datetime, timedelta

from fastapi import APIRouter, Depends
from pydantic import BaseModel

from . import db
from .auth import proved
from .forget import records

router = APIRouter(prefix="/api/history")
TWO = {"co", "com", "net", "org", "gov", "ac", "edu", "gob", "go", "or", "ne"}


def site_of(host: str) -> str:
    """shop.example.co.uk -> example.co.uk. Good enough for grouping, without the full public suffix list."""
    p = host.split(".")
    if len(p) < 3 or p[-1].isdigit() or ":" in host:
        return host
    return ".".join(p[-3:] if len(p[-1]) == 2 and p[-2] in TWO else p[-2:])


@router.get("/sites")
async def sites(device: str | None = None, since: datetime | None = None):
    """Visits: connections of a browser to one site, with less than 30 minutes between them."""
    d, a = ("AND device=%s", [device]) if device else ("", [])
    found = await db.rows(
        f"""SELECT id, at, device, app, host, kind, body->>'path' AS path, body->>'tracker' AS tracker
            FROM records WHERE kind IN ('flow','http') AND body->>'browser'='true' AND host IS NOT NULL
              AND at > coalesce(%s, now() - interval '90 days') {d} ORDER BY at LIMIT 200000""", since, *a)
    open_, visits, with_ = {}, [], {}
    last_site: dict[str, str] = {}
    for r in found:
        if r["tracker"] not in (None, "", "false"):
            if s := last_site.get(r["device"]):
                with_.setdefault(s, {}).setdefault(r["host"], 0)
                with_[s][r["host"]] += 1
            continue
        site = site_of(r["host"])
        last_site[r["device"]] = site
        key = (r["device"], site)
        v = open_.get(key)
        if not v or r["at"] - v["until"] > timedelta(minutes=30):
            v = {"site": site, "device": r["device"], "app": r["app"], "at": r["at"], "until": r["at"], "connections": 0,
                 "pages": []}
            open_[key] = v
            visits.append(v)
        v["until"] = r["at"]
        v["connections"] += 1
        if r["path"] and len(v["pages"]) < 50:
            v["pages"].append({"id": r["id"], "at": r["at"], "url": f"{r['host']}{r['path']}"})
    visits.reverse()
    return {"visits": visits[:2000], "with": {s: sorted(h.items(), key=lambda x: -x[1])[:20] for s, h in with_.items()}}


class Forget(BaseModel):
    site: str


@router.post("/forget")
async def forget(f: Forget, b=Depends(proved)):
    """Delete a browser's records for one site. Evidence stays."""
    found = await db.rows("SELECT id FROM records WHERE kind IN ('flow','http') AND body->>'browser'='true' AND (host=%s OR host LIKE %s)",
                          f.site, "%." + f.site.replace("%", "").replace("_", "\\_"))
    n = await records([r["id"] for r in found])
    await db.audit(b["name"], "Forgot a site", records=n)  # the log does not name the site
    return {"deleted": n}


@router.get("/apps")
async def opened(device: str | None = None):
    """Each time an app was open, from Android's usage access."""
    d, a = ("AND r.device=%s", [device]) if device else ("", [])
    found = await db.rows(
        f"""SELECT r.id, r.at, r.device, r.app, r.body->>'action' AS action FROM records r
            WHERE r.kind='app.use' AND r.at > now() - interval '90 days' {d} ORDER BY r.at LIMIT 50000""", *a)
    out, now = [], {}
    for r in found:
        key = r["device"]
        if r["action"] in ("closed", "opened", "screen_off") and key in now:
            now.pop(key)["until"] = r["at"]
        if r["action"] == "opened" and r["app"]:
            now[key] = {"app": r["app"], "device": r["device"], "at": r["at"], "until": None}
            out.append(now[key])
    names = {r["app"]: r["name"] for r in await db.rows("SELECT DISTINCT ON (app) app, body->>'name' AS name FROM records WHERE kind='app' ORDER BY app, at DESC")}
    return [{**x, "name": names.get(x["app"]) or x["app"]} for x in reversed(out)][:2000]
