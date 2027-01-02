"""Jobs that run by the clock: cleaning, backups, satellite orbits, and packs for sequences the phone wants analysed."""

import asyncio
import csv
import hashlib
import io
import logging
import os
import shutil
import tarfile
import time
from datetime import datetime, timedelta
from pathlib import Path

import httpx
from psycopg.conninfo import conninfo_to_dict
from psycopg.types.json import Jsonb

from . import ble, config, db, keylog, packet_store, street
from .ai_api import build
from .cleaning import DEFAULT_RULES, KEEP_GROUPS, periods

log = logging.getLogger("backchatter.worker")
CELESTRAK = "https://celestrak.org/NORAD/elements/gp.php?GROUP={}&FORMAT=csv"
SYSTEMS = {"GPS": "gps-ops", "GLONASS": "glo-ops", "Galileo": "galileo", "BeiDou": "beidou"}
STARTER, FRESH = Path(__file__).parent / "starter", 6 * 3600


async def clean() -> str:
    """Delete what is past its period, round old places if asked, and drop files nobody points to. Evidence is never touched."""
    t0, deleted = time.monotonic(), {}
    for name, days in (await periods()).items():
        if days:
            n = await db.run("DELETE FROM records WHERE kind=ANY(%s) AND at < now()-make_interval(days=>%s) AND NOT evidence", KEEP_GROUPS[name][0], days)
            if n:
                deleted[name] = n
    rounded = 0
    if (DEFAULT_RULES | await db.setting("rules", {}))["round"]:
        rounded = await db.run("UPDATE records SET lat=round(lat::numeric,3), lon=round(lon::numeric,3), rounded_m=100 WHERE lat IS NOT NULL "
                               "AND coalesce(rounded_m,0)<100 AND at<now()-interval '30 days' AND NOT evidence")
    # A file's own edited copies go with it. Unfinished uploads get a week.
    gone = await db.rows("DELETE FROM files f WHERE f.at < now()-CASE WHEN f.complete THEN interval '1 day' ELSE interval '7 days' END "
                         "AND NOT EXISTS (SELECT 1 FROM record_files x WHERE x.sha=coalesce(f.parent,f.sha)) RETURNING sha")
    for f in gone:
        path = config.FILES / f["sha"][:2] / f["sha"]
        path.unlink(missing_ok=True)
        path.with_suffix(".part").unlink(missing_ok=True)
    await db.run("DELETE FROM ai_runs WHERE at < now()-interval '1 year'")
    await db.run("DELETE FROM batches WHERE received < now()-interval '90 days'")
    await db.run("DELETE FROM browsers WHERE ended < now()-interval '90 days'")
    await asyncio.to_thread(street.tidy)
    await packet_store.sweep()
    await db.run("INSERT INTO cleanings (deleted,rounded,files,seconds) VALUES (%s,%s,%s,%s)", Jsonb(deleted), rounded, len(gone), time.monotonic() - t0)
    return f"{sum(deleted.values())} records deleted"


async def starter() -> None:
    """Orbits that came with the image, so the page works before the first download, or without one."""
    for f in STARTER.glob("*.csv"):
        try:
            await store_orbits(f.stem, f.read_text())
        except (ValueError, KeyError) as e:
            log.warning("starter orbits %s: %s", f.stem, e)


async def orbits() -> str:
    """One system that fails doesn't hold back the others. CelesTrak blocks servers that ask again after a refusal, or that ask
    for the same data twice within 2 hours, so what arrived isn't asked for again and a refusal ends the round."""
    got = await db.setting("orbits_got", {})
    trouble = None
    async with httpx.AsyncClient(timeout=60, follow_redirects=True, headers={"User-Agent": street.AGENT}) as h:
        for system, group in SYSTEMS.items():
            if time.time() - got.get(system, 0) < FRESH:
                continue
            try:
                r = await h.get(CELESTRAK.format(group))
                r.raise_for_status()
                await store_orbits(system, r.text)
                got[system] = time.time()
                await db.set_setting("orbits_got", got)
            except httpx.HTTPError as e:
                trouble, wait = street.reason(e), 10 if isinstance(e, httpx.TransportError) else 120
                break
            except (ValueError, KeyError) as e:
                trouble, wait = f"{system}: {e}", 120
    await db.run("DELETE FROM orbits WHERE epoch < now()-interval '400 days'")
    if trouble:
        # 10 minutes after no connection, 2 hours after a refusal, and twice as long each time after that
        n = await db.redis.incr("orbits:failed")
        await db.redis.set("orbits:wait", "1", ex=min(wait * 2 ** (n - 1), 1440) * 60)
        raise RuntimeError(trouble)
    await db.redis.delete("orbits:failed")
    return f"{(await db.row('SELECT count(DISTINCT norad) AS n FROM orbits'))['n']} satellites"


async def orbits_due() -> bool:
    got = await db.setting("orbits_got", {})
    return any(time.time() - got.get(s, 0) > FRESH for s in SYSTEMS) and not await db.redis.exists("orbits:wait")


async def store_orbits(system: str, text: str) -> int:
    n = 0
    for row in csv.DictReader(io.StringIO(text)):
        if not row.get("NORAD_CAT_ID"):
            raise ValueError("CelesTrak sent something that is not orbit data")
        name = row["OBJECT_NAME"].strip()
        inside = name[name.rfind("(") + 1:name.rfind(")")] if "(" in name else ""
        prn = {"GPS": inside.removeprefix("PRN ").strip(), "BeiDou": inside.removeprefix("C")}.get(system, "")
        row |= {"SYSTEM": system, "PRN": int(prn) if prn.isdigit() else None}
        await db.run("INSERT INTO orbits (norad,epoch,name,omm) VALUES (%s,%s,%s,%s) ON CONFLICT DO NOTHING", int(row["NORAD_CAT_ID"]),
                     row["EPOCH"] + "+00", name, Jsonb(row))
        n += 1
    return n


async def sh(*args, env=None, stdout=None) -> None:
    p = await asyncio.create_subprocess_exec(*args, env=env, stdout=stdout, stderr=asyncio.subprocess.PIPE)
    _, err = await p.communicate()
    if p.returncode:
        raise RuntimeError(f"{args[0]} failed: {err.decode()[-300:]}")


def sha256_of(path: Path) -> str:
    with open(path, "rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


async def backup() -> str:
    """A database dump and the server's keys, encrypted to a key you keep elsewhere. Files are added once, each on its own."""
    to = os.environ.get("BACKUP_RECIPIENT", "")
    if not to:
        raise RuntimeError("Set BACKUP_RECIPIENT in the .env file to turn on backups")
    stamp, work = datetime.now().strftime("%Y-%m-%d_%H%M"), config.BACKUPS / ".work"
    shutil.rmtree(work, ignore_errors=True)
    work.mkdir(parents=True, mode=0o700)
    try:
        # The address goes in through the environment, because arguments show in the process list.
        at = {"host": "PGHOST", "port": "PGPORT", "user": "PGUSER", "password": "PGPASSWORD", "dbname": "PGDATABASE"}
        where = {at[k]: str(v) for k, v in conninfo_to_dict(config.DATABASE_URL).items() if k in at}
        # Bluetooth stays out, because it lives for 1 day. Whole packets stay out too, and so does the list of where they lie. They are large and live for days only.
        await sh("pg_dump", "--format=custom", "--exclude-table-data=packet_*", f"--exclude-table-data={ble.TABLE}",
                 f"--file={work}/database.dump", env={**os.environ, **where})
        await sh("pg_restore", "--list", f"{work}/database.dump", stdout=asyncio.subprocess.DEVNULL)  # the dump can be read back

        def pack():
            with tarfile.open(work / "all.tar", "w") as t:
                t.add(work / "database.dump", "database.dump")
                for folder in {config.KEYS, config.AI_KEYS}:
                    for f in folder.glob("*.key"):
                        t.add(f, f"keys/{f.name}")

        await asyncio.to_thread(pack)
        await sh("age", "-r", to, "-o", f"{work}/out.age", f"{work}/all.tar")
        (work / "out.age").rename(config.BACKUPS / f"backchatter-{stamp}.tar.age")
    finally:
        shutil.rmtree(work, ignore_errors=True)
    (config.BACKUPS / "files").mkdir(exist_ok=True)
    have, left = {f["sha"] for f in await db.rows("SELECT sha FROM files WHERE complete")}, []
    for sha in sorted(have):
        out, file = config.BACKUPS / "files" / f"{sha}.age", config.FILES / sha[:2] / sha
        if out.exists():
            continue
        try:  # one file that can't be saved doesn't keep the others out
            if await asyncio.to_thread(sha256_of, file) != sha:
                raise RuntimeError("it is damaged")
            await sh("age", "-r", to, "-o", f"{out}.part", str(file))
            os.replace(f"{out}.part", out)
        except (OSError, RuntimeError) as e:
            log.warning("file %s is not in the backup: %s", sha, e)
            left.append(sha[:12])
    old = time.time() - 30 * 86400
    for f in config.BACKUPS.glob("backchatter-*.tar.age"):
        if f.stat().st_mtime < old:
            f.unlink()
    for f in (config.BACKUPS / "files").glob("*.age"):
        if f.stem not in have and f.stat().st_mtime < old:
            f.unlink()
    if left:
        raise RuntimeError(f"backchatter-{stamp}.tar.age is saved, but {len(left)} of {len(have)} files are missing or damaged on this server and not in the backup: "
                           + ", ".join(left[:5]) + (" and more" if len(left) > 5 else ""))
    return f"backchatter-{stamp}.tar.age"


async def sequences() -> None:
    """A finished capture sequence with `analyse` gets a pack. With Ollama it starts by itself, a cloud model waits for the owner."""
    for s in await db.rows(
            "SELECT id, body FROM records r WHERE kind='session' AND body->>'analyse'='true' AND body->>'end' IS NOT NULL "
            "AND received < now()-interval '1 minute' AND NOT EXISTS (SELECT 1 FROM ai_runs a WHERE a.source->>'session'=r.id::text)"):
        p = await db.row("SELECT * FROM ai_providers WHERE enabled AND model IS NOT NULL ORDER BY id<>'ollama' LIMIT 1")
        if not p:
            return
        q = s["body"].get("intent") or "What did the apps do, and is anything in it a security or privacy problem?"
        run = await db.row("INSERT INTO ai_runs (question,source,provider,model) VALUES (%s,%s,%s,%s) RETURNING id", str(q)[:2000],
                           Jsonb({"session": str(s["id"]), "contents": False}), p["id"], p["model"])
        n, _ = await build(run["id"], {"session": str(s["id"])})
        if n and p["id"] == "ollama":
            await db.run("UPDATE ai_runs SET state='queued' WHERE id=%s", run["id"])
            await db.redis.publish("ai", "run")


async def job(name: str, fn) -> None:
    try:
        note, ok = await fn(), True
    except Exception as e:  # noqa: BLE001
        log.warning("%s: %s", name, e)
        if isinstance(e, httpx.TransportError | httpx.ProxyError):
            e = RuntimeError(street.reason(e))
        note, ok = (str(e) if isinstance(e, RuntimeError) else f"{type(e).__name__}: {e}")[:300], False
    await db.run("INSERT INTO jobs VALUES (%s,now(),%s,%s) ON CONFLICT (name) DO UPDATE SET last=now(), ok=excluded.ok, note=excluded.note", name, ok, note)


def due(last: datetime | None, hour: int, minute: int) -> bool:
    """Once a day, at or after the given local time."""
    now = datetime.now().astimezone()
    today = now.replace(hour=hour, minute=minute, second=0, microsecond=0)
    when = today if now >= today else today - timedelta(days=1)
    return last is None or last < when


async def forget() -> None:
    """Bluetooth goes after a day, to the minute. On its own, because a long backup holds up the other jobs."""
    while True:
        try:
            await job("bluetooth cleaning", ble.forget)
        except Exception:  # noqa: BLE001
            log.exception("bluetooth cleaning")
        await asyncio.sleep(60)


async def main() -> None:
    logging.basicConfig(level="INFO")
    logging.getLogger("httpx").setLevel("WARNING")
    async with db.lifespan():
        forgetting = asyncio.create_task(forget())  # the name keeps it from being collected as garbage
        await starter()
        while not forgetting.done():
            last = {j["name"]: j["last"] for j in await db.rows("SELECT * FROM jobs")}
            asked = {n for n in ("cleaning", "backup", "orbits") if await db.redis.delete(f"run:{n}")}
            if "cleaning" in asked or due(last.get("cleaning"), 2, 30):
                await job("cleaning", clean)
            if "backup" in asked or due(last.get("backup"), 3, 0):
                await job("backup", backup)
            if "orbits" in asked or await orbits_due():
                await job("orbits", orbits)
            try:
                await sequences()
            except Exception:  # noqa: BLE001
                log.exception("sequences")
            try:
                await packet_store.tidy()
                await keylog.work()
            except Exception:  # noqa: BLE001
                log.exception("packets")
            await asyncio.sleep(10)


if __name__ == "__main__":
    asyncio.run(main())
