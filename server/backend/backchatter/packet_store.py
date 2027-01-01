"""Whole packets on disk: taking them in, finding them again, and deleting the oldest.

A phone sends a run (one start of its VPN) as numbered messages. Each run is written to the end of its current file, which
is closed after 64 MB or an hour. In it, the packets of one connection in one message form a chunk, encrypted on its own and
tied to device, run, message and connection, so a chunk can't be forged or put in another's place. Postgres knows where each
chunk lies. Order makes it safe: write, fsync, commit, answer. A write that was cut off lies behind the size in Postgres and
the next one overwrites it.
"""

import asyncio
import itertools
import json
import os
import re
import shutil
import struct
import time
import uuid
from dataclasses import dataclass, field
from functools import lru_cache

from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.hkdf import HKDF

from . import config, crypto, db, records, tls

FOLDER = config.DATA / "packets"
HEAD, packets = tls.HEAD, tls.unpack  # how packets lie in a chunk
MAX_BODY, MAX_PLAIN = 4 * 1024 * 1024, 8 * 1024 * 1024
FILE, HOUR = 64 * 1024 * 1024, 3_600_000_000
DEFAULT = {"days": 7, "bytes": 20_000_000_000}
SPARE = 1_000_000_000  # left free on the disk, or the database stops with it
OVERHEAD = 12 + 16  # nonce and tag around each chunk


class Damaged(Exception):
    pass


async def limits() -> dict:
    return DEFAULT | await db.setting("packets", {})


@lru_cache(maxsize=64)
def _cipher(device: str, run: str) -> AESGCM:
    return AESGCM(HKDF(hashes.SHA256(), 32, None, f"backchatter/1 packets {device} {run}".encode()).derive(crypto._key_file("packets.key")))


def _bound(device: str, run: str, seq: int, flow: int) -> bytes:
    return f"{device} {run} {seq} {flow}".encode()


def _path(ident: int) -> str:
    return os.path.join(FOLDER, f"{int(ident)}.bin")


# Key logs: lines such as CLIENT_RANDOM <random> <secret>, as any tool with SSLKEYLOGFILE writes them
LOGGED = re.compile(r"(CLIENT_RANDOM|(?:CLIENT|SERVER)_(?:HANDSHAKE_TRAFFIC_SECRET|TRAFFIC_SECRET_\d{1,6}))[ \t]+([0-9A-Fa-f]{64})[ \t]+((?:[0-9A-Fa-f]{64}|[0-9A-Fa-f]{96}))\s*")


def read_log(lines) -> tuple[dict[tuple[bytes, str], bytes], int, int]:
    """The secrets in a key log, how many lines gave one, and how many were something else. Comments don't count."""
    found, used, other = {}, 0, 0
    for line in lines:
        m = LOGGED.fullmatch(line) if isinstance(line, str) else None
        if m and (m[1] != "CLIENT_RANDOM" or len(m[3]) == 96):
            found[(bytes.fromhex(m[2]), m[1])] = bytes.fromhex(m[3])
            used += 1
        elif not isinstance(line, str) or line.strip() and not line.lstrip().startswith("#"):
            other += 1
    return found, used, other


def _keys() -> AESGCM:
    return AESGCM(HKDF(hashes.SHA256(), 32, None, b"backchatter/1 key log").derive(crypto._key_file("packets.key")))


def seal_keys(found: dict[tuple[bytes, str], bytes]) -> list[tuple[bytes, str, bytes]]:
    aes, out = _keys(), []
    for (random, label), secret in found.items():
        nonce = os.urandom(12)
        out.append((random, label, nonce + aes.encrypt(nonce, secret, random + label.encode())))
    return out


async def save_keys(c, rows: list[tuple[bytes, str, bytes]]) -> None:
    """The newest secret counts, so a wrong one can be replaced, and the connections it names are tried again."""
    await c.execute("INSERT INTO packet_keys (random,label,secret) SELECT * FROM unnest(%s::bytea[],%s::text[],%s::bytea[]) "
                    "ON CONFLICT (random,label) DO UPDATE SET secret=excluded.secret, at=now()", [list(x) for x in zip(*rows, strict=True)])
    await c.execute("UPDATE packet_tls SET tried=0 WHERE random=ANY(%s)", ([r[0] for r in rows],))


async def keys_of(randoms: list[bytes]) -> dict[bytes, dict[str, bytes]]:
    aes, out = _keys(), {}
    for k in await db.rows("SELECT random,label,secret FROM packet_keys WHERE random=ANY(%s)", randoms):
        random, secret = bytes(k["random"]), bytes(k["secret"])
        out.setdefault(random, {})[k["label"]] = aes.decrypt(secret[:12], secret[12:], random + k["label"].encode())
    return out


def write_log(keys: dict[bytes, dict[str, bytes]]) -> str:
    return "".join(f"{label} {random.hex()} {secret.hex()}\n" for random, s in sorted(keys.items()) for label, secret in sorted(s.items()))


async def prune_keys() -> None:
    """Keys go with the last packets they open. One that never fitted anything waits for a week."""
    await mark_keys()
    await db.run("DELETE FROM packet_keys k WHERE (matched OR at < now()-make_interval(days => %s)) AND NOT EXISTS "
                 "(SELECT 1 FROM packet_tls t JOIN packet_chunks c ON c.run=t.run AND c.flow=t.n WHERE t.random=k.random)", min(7, (await limits())["days"]))


async def mark_keys() -> None:
    await db.run("UPDATE packet_keys k SET matched=true WHERE NOT matched AND EXISTS (SELECT 1 FROM packet_tls t WHERE t.random=k.random)")


# Taking messages in ------------------------------------------------------------------


@dataclass
class Message:
    run: str
    seq: int
    lost: int
    flows: list[dict]
    chunks: list[dict] = field(default_factory=list)
    keys: list[tuple[bytes, str, bytes]] = field(default_factory=list)
    skipped: int = 0


def _short(v) -> str | None:
    return str(v).replace("\x00", "")[:300] if v not in (None, "") else None


def _number(v, most: int) -> int:
    if isinstance(v, bool) or not isinstance(v, int) or not 0 <= v <= most:
        raise ValueError("a number is out of range")
    return v


def unpack(plain: bytes, device: str) -> Message:
    """Read one message and encrypt its packets, connection by connection. Raises ValueError when anything doesn't fit."""
    line, _, _ = plain.partition(b"\n")
    try:
        h = records.read(line)
        m = Message(str(uuid.UUID(h["run"])), _number(h["seq"], 2**31 - 2), _number(h.get("lost") or 0, 2**53), [], skipped=_number(h.get("skipped") or 0, max(0, h["seq"] - 1)))
        if not m.seq:
            raise ValueError("seq starts at 1")
        for f in h.get("flows") or []:
            m.flows.append({"n": _number(f["n"], 2**32 - 1), "id": str(uuid.UUID(f["id"])) if f.get("id") else None,
                            "app": _short(f.get("app")), "host": (_short(f.get("host")) or "").lower() or None})
        if isinstance(h.get("keys"), list):
            m.keys = seal_keys(read_log(h["keys"])[0])
    except (KeyError, TypeError, AttributeError, RecursionError) as e:
        raise ValueError("the first line is not complete") from e
    found: dict[int, list] = {}
    view, at, end, size = memoryview(plain), len(line) + 1, len(plain), HEAD.size
    while at < end:
        try:
            n, us, real, kept = HEAD.unpack_from(plain, at)
        except struct.error as e:
            raise ValueError("a packet is cut short") from e
        stop = at + size + kept
        if stop > end or kept > real or us >= 2**53:
            raise ValueError("a packet is cut short or its header is wrong")
        c = found.get(n)
        if c is None:
            found[n] = [[view[at:stop]], real, us, us]
        else:
            c[0].append(view[at:stop])
            c[1] += real
            if us < c[2]:
                c[2] = us
            elif us > c[3]:
                c[3] = us
        at = stop
    aes = _cipher(device, m.run)
    for n, (parts, real, first, last) in found.items():
        nonce = os.urandom(12)
        m.chunks.append({"flow": n, "packets": len(parts), "bytes": real, "first": first, "last": last,
                         "data": nonce + aes.encrypt(nonce, b"".join(parts), _bound(device, m.run, m.seq, n))})
    return m


def have(got) -> int:
    """The last message of the unbroken row that starts at 1."""
    return next((r.upper - 1 for r in got if r.lower == 1), 0)


def _write(ident: int, at: int, chunks: list[bytes]) -> None:
    new, view = at == 0, memoryview(b"".join(chunks))
    if new:
        FOLDER.mkdir(parents=True, exist_ok=True, mode=0o700)
    # A new file starts empty, also when one with its number was left by a server that was restored from a backup.
    fd = os.open(_path(ident), os.O_WRONLY | os.O_CREAT | (os.O_TRUNC if new else 0), 0o600)
    try:
        while view:
            done = os.pwrite(fd, view, at)
            view, at = view[done:], at + done
        os.fdatasync(fd)
    finally:
        os.close(fd)
    if new:
        folder = os.open(FOLDER, os.O_RDONLY)
        try:
            os.fsync(folder)
        finally:
            os.close(folder)


async def store(device: str, messages: list[Message]) -> tuple[int, list[dict]]:
    """Put messages of one run on disk. Returns `have` and the connections that moved. Only then may the phone delete its copy."""
    run, most = messages[0].run, (await limits())["bytes"]
    async with db.pool.connection() as c:
        # This locks the run until the commit, so two connections can't write over each other.
        r = await (await c.execute("INSERT INTO packet_runs (device,run) VALUES (%s,%s) ON CONFLICT (device,run) DO UPDATE SET seen=now() RETURNING id,got",
                                   (device, run))).fetchone()
        new: dict[int, Message] = {}
        for m in messages:
            if m.seq not in new and not any(m.seq in x for x in r["got"]):
                new[m.seq] = m
        if not new:
            return have(r["got"]), []
        chunks = [(m, k) for m in new.values() for k in m.chunks]
        if chunks:
            first, last = min(k["first"] for _, k in chunks), max(k["last"] for _, k in chunks)
            f = await (await c.execute("SELECT id,size,first_us FROM packet_files WHERE run=%s AND NOT kept ORDER BY id DESC LIMIT 1", (r["id"],))).fetchone()
            # Files stay small next to the limit, because they are deleted whole.
            if not f or f["size"] >= min(FILE, most // 20) or abs(last - f["first_us"]) > HOUR:
                f = await (await c.execute("INSERT INTO packet_files (run,first_us,last_us) VALUES (%s,%s,%s) RETURNING id,size", (r["id"], first, last))).fetchone()
            rows, at = [], f["size"]
            for m, k in chunks:
                rows.append((r["id"], k["flow"], m.seq, f["id"], at, len(k["data"]), k["packets"], k["first"], k["last"]))
                at += len(k["data"])
            await asyncio.to_thread(_write, f["id"], f["size"], [k["data"] for _, k in chunks])
            await c.execute("INSERT INTO packet_chunks SELECT * FROM unnest(%s::int[],%s::bigint[],%s::int[],%s::bigint[],%s::bigint[],%s::int[],%s::int[],%s::bigint[],%s::bigint[])",
                            [list(x) for x in zip(*rows, strict=True)])
            await c.execute("UPDATE packet_files SET size=%s, first_us=least(first_us,%s), last_us=greatest(last_us,%s), received=now() WHERE id=%s", (at, first, last, f["id"]))
        flows: dict[int, dict] = {}
        empty = {"id": None, "app": None, "host": None, "packets": 0, "bytes": 0, "first": None, "last": None}
        for m in new.values():
            for x in m.flows:
                t = flows.setdefault(x["n"], dict(empty))
                t.update({k: v for k, v in x.items() if k != "n" and v})
            for k in m.chunks:
                t = flows.setdefault(k["flow"], dict(empty))
                t["packets"] += k["packets"]
                t["bytes"] += k["bytes"]
                t["first"] = min(t["first"] or k["first"], k["first"])
                t["last"] = max(t["last"] or 0, k["last"])
        moved = []
        if flows:
            moved = await (await c.execute(
                """INSERT INTO packet_flows AS f (run,n,record,app,host,packets,bytes,first_us,last_us)
                   SELECT %s::int, * FROM unnest(%s::bigint[],%s::uuid[],%s::text[],%s::text[],%s::bigint[],%s::bigint[],%s::bigint[],%s::bigint[])
                   ON CONFLICT (run,n) DO UPDATE SET record=coalesce(excluded.record,f.record), app=coalesce(excluded.app,f.app), host=coalesce(excluded.host,f.host),
                     packets=f.packets+excluded.packets, bytes=f.bytes+excluded.bytes, first_us=least(f.first_us,excluded.first_us), last_us=greatest(f.last_us,excluded.last_us)
                   RETURNING record AS id, app, host, packets, bytes, first_us AS first, last_us AS last,
                     EXISTS (SELECT 1 FROM records x WHERE x.id=f.record) AS ended""",
                [r["id"], list(flows), *([t[k] for t in flows.values()] for k in empty)])).fetchall()
        for m in new.values():
            if m.lost:
                await c.execute("INSERT INTO packet_gaps VALUES (%s,%s,%s)", (r["id"], m.seq, m.lost))
        if keys := {(k[0], k[1]): k for m in new.values() for k in m.keys}:
            await save_keys(c, [keys[k] for k in sorted(keys)])
        # A message may say that the phone had to drop the ones just before it. They count as received, or the row would stay broken.
        got = await (await c.execute("UPDATE packet_runs SET got=got+(SELECT range_agg(int4range(a,s+1)) FROM unnest(%s::int[],%s::int[]) x(a,s)) WHERE id=%s RETURNING got",
                                     ([m.seq - m.skipped for m in new.values()], list(new), r["id"]))).fetchone()
    return have(got["got"]), moved


async def reached(device: str, run: uuid.UUID) -> int:
    r = await db.row("SELECT got FROM packet_runs WHERE device=%s AND run=%s", device, run)
    return have(r["got"]) if r else 0


class Pulse:
    """Tells open pages which connections moved, twice a second at most, however fast packets come."""

    def __init__(self):
        self.flows: dict[tuple, dict] = {}
        self.task: asyncio.Task | None = None

    def add(self, device: str, moved: list[dict]) -> None:
        for f in moved:
            if f["id"] and f["packets"]:
                self.flows[(device, f["id"])] = {**f, "id": str(f["id"])}
        if self.flows and (self.task is None or self.task.done()):
            self.task = asyncio.create_task(self.beat())

    async def beat(self) -> None:
        while self.flows:
            now, self.flows = self.flows, {}
            for device, group in itertools.groupby(sorted(now, key=lambda k: k[0]), key=lambda k: k[0]):
                newest = sorted((now[k] for k in group), key=lambda f: f["last"], reverse=True)[:40]
                await db.redis.publish("live", json.dumps({"type": "packets", "device": device, "flows": newest}))
            await asyncio.sleep(0.5)


# Reading -----------------------------------------------------------------------------------

# Everything `read` needs to know about a chunk
PLACE = "SELECT c.*, r.device, r.run AS name FROM packet_chunks c JOIN packet_runs r ON r.id=c.run "


def _read(chunks: list[dict]) -> list[bytes | None]:
    """The packets of some chunks, as the phone sent them. None for one whose file is gone."""
    out, files = [], {}
    try:
        for c in chunks:
            if c["file"] not in files:
                try:
                    files[c["file"]] = os.open(_path(c["file"]), os.O_RDONLY)
                except FileNotFoundError:
                    files[c["file"]] = None
            if files[c["file"]] is None:
                out.append(None)
                continue
            data = os.pread(files[c["file"]], c["size"], c["pos"])
            try:
                out.append(_cipher(c["device"], str(c["name"])).decrypt(data[:12], data[12:], _bound(c["device"], str(c["name"]), c["seq"], c["flow"])))
            except (InvalidTag, ValueError) as e:
                raise Damaged("These packets were changed or damaged on the server's disk") from e
    finally:
        for fd in files.values():
            if fd is not None:
                os.close(fd)
    return out


async def read(chunks: list[dict]) -> list[bytes]:
    """Decrypted chunks, in order. One that was moved meanwhile is looked up again, one that was deleted comes back empty."""
    out = await asyncio.to_thread(_read, chunks)
    for i, c in enumerate(chunks):
        if out[i] is None:
            again = await db.row(PLACE + "WHERE c.run=%s AND c.flow=%s AND c.seq=%s", c["run"], c["flow"], c["seq"])
            out[i] = (await asyncio.to_thread(_read, [again]))[0] if again else None
    return [x or b"" for x in out]


# Deleting ----------------------------------------------------------------------------------

# By the packets' own time, so what an old run catches up on goes first. A phone's clock that is ahead doesn't help.
AGE = "least(p.last_us, extract(epoch FROM p.received)*1000000)"
LOOSE = ("(NOT p.kept OR EXISTS (SELECT 1 FROM packet_chunks c WHERE c.file=p.id AND NOT EXISTS "
         "(SELECT 1 FROM packet_owned o WHERE o.run=c.run AND o.flow=c.flow AND o.seq=c.seq)))")


async def used() -> int:
    return (await db.row("SELECT coalesce(sum(size),0)::bigint AS n FROM packet_files"))["n"]


async def room(limit: int, now: int) -> int:
    """What packets may take up: the owner's limit, or less when the disk is nearly full."""
    free = (await asyncio.to_thread(shutil.disk_usage, config.DATA if config.DATA.exists() else "/")).free
    return min(limit, max(0, now + free - SPARE))


async def tidy() -> None:
    """Delete files past their days, then the oldest while there are too many. Connections held as evidence keep their packets."""
    async with db.pool.connection() as lock:
        if not (await (await lock.execute("SELECT pg_try_advisory_xact_lock(7268) AS ok")).fetchone())["ok"]:
            return  # the other service is at it
        most = await limits()
        old = int((time.time() - most["days"] * 86400) * 1e6)
        for f in await db.rows(f"SELECT p.id FROM packet_files p WHERE {AGE}<%s AND {LOOSE}", old):
            await drop(f["id"])
            await prune_keys()
        while (now := await used()) > await room(most["bytes"], now):
            f = await db.rows(f"SELECT p.id FROM packet_files p WHERE {LOOSE} ORDER BY {AGE}, p.id LIMIT 2")
            if len(f) < 2:
                return
            await drop(f[0]["id"])
            await prune_keys()
            await db.redis.set("packets:full", "1", ex=3600)


_since = [0.0, 0]


async def tidy_soon(stored: int) -> None:
    """After a write: look once a second, or every 16 MB, so a fast stream can't run far past the limit."""
    _since[1] += stored
    if time.monotonic() - _since[0] > 1 or _since[1] > 16 * 1024 * 1024:
        _since[:] = time.monotonic(), 0
        await tidy()


def _keep(old: int, new: int, parts: list[dict]) -> int:
    """Copy chunks as they are. What ties them to their place in the run doesn't depend on the file."""
    a, at = os.open(_path(old), os.O_RDONLY), 0
    try:
        for i in range(0, len(parts), 16):
            data = [os.pread(a, p["size"], p["pos"]) for p in parts[i:i + 16]]
            _write(new, at, data)
            at += sum(map(len, data))
    finally:
        os.close(a)
    return at


async def drop(ident: int, everything: bool = False) -> None:
    """Delete one file. The chunks of evidence in it move to a new one first."""
    async with db.pool.connection() as c:
        f = await (await c.execute("SELECT run FROM packet_files WHERE id=%s", (ident,))).fetchone()
        if not f:
            return
        await c.execute("SELECT 1 FROM packet_runs WHERE id=%s FOR UPDATE", (f["run"],))
        keep = await (await c.execute("SELECT flow,seq,pos,size,first_us,last_us FROM packet_owned WHERE file=%s ORDER BY pos", (ident,))).fetchall()
        if keep and os.path.exists(_path(ident)):
            new = (await (await c.execute("INSERT INTO packet_files (run,kept,first_us,last_us,received) SELECT run,true,%s,%s,received FROM packet_files WHERE id=%s RETURNING id",
                                          (min(k["first_us"] for k in keep), max(k["last_us"] for k in keep), ident))).fetchone())["id"]
            size = await asyncio.to_thread(_keep, ident, new, keep)
            places = list(itertools.accumulate((k["size"] for k in keep), initial=0))[:-1]
            await c.execute("UPDATE packet_chunks c SET file=%s, pos=x.pos FROM unnest(%s::bigint[],%s::int[],%s::bigint[]) AS x(flow,seq,pos) WHERE c.run=%s AND c.flow=x.flow AND c.seq=x.seq",
                            (new, [k["flow"] for k in keep], [k["seq"] for k in keep], places, f["run"]))
            await c.execute("UPDATE packet_files SET size=%s WHERE id=%s", (size, new))
        await c.execute("DELETE FROM packet_files WHERE id=%s", (ident,))
    await asyncio.to_thread(_unlink, ident)


def _unlink(ident: int) -> None:
    try:
        os.unlink(_path(ident))
    except FileNotFoundError:
        pass


def _blank(chunks: list[dict]) -> None:
    for c in chunks:
        try:
            fd = os.open(_path(c["file"]), os.O_WRONLY)
        except FileNotFoundError:
            continue
        try:
            os.pwrite(fd, bytes(c["size"]), c["pos"])
        finally:
            os.close(fd)


async def forget(records: list[uuid.UUID]) -> None:
    """The owner deleted connections, so their packets go too. Their place in the file is overwritten and goes with the file."""
    flows = await db.rows("SELECT f.run,f.n FROM packet_flows f WHERE f.record=ANY(%s)", records)
    if not flows:
        return
    await mark_keys()
    for f in flows:
        async with db.pool.connection() as c:
            await c.execute("SELECT 1 FROM packet_runs WHERE id=%s FOR UPDATE", (f["run"],))
            gone = await (await c.execute("DELETE FROM packet_chunks WHERE run=%s AND flow=%s RETURNING file,pos,size", (f["run"], f["n"]))).fetchall()
            await c.execute("DELETE FROM packet_flows WHERE run=%s AND n=%s", (f["run"], f["n"]))
            await asyncio.to_thread(_blank, gone)
    await prune_keys()


async def forget_device(device: str) -> None:
    for f in await db.rows(f"SELECT p.id FROM packet_files p JOIN packet_runs u ON u.id=p.run WHERE u.device=%s AND {LOOSE}", device):
        await drop(f["id"])
    await prune_keys()
    await forget_names("u.device=%s", device)


async def forget_names(which: str, *args) -> None:
    """Apps and servers of connections that have neither packets nor a record any more."""
    await db.run(f"DELETE FROM packet_flows f USING packet_runs u WHERE u.id=f.run AND {which} AND NOT EXISTS (SELECT 1 FROM packet_chunks c WHERE c.run=f.run AND c.flow=f.n) "
                 "AND NOT EXISTS (SELECT 1 FROM records r WHERE r.id=f.record AND r.device=u.device)", *args)


async def sweep() -> None:
    """Once a night: names and runs the phone is done with, and files nobody knows, left by a crash."""
    await forget_names("coalesce(f.last_us,0) < extract(epoch FROM now()-interval '1 day')*1000000")
    await db.run("DELETE FROM packet_runs u WHERE seen < now()-interval '30 days' AND NOT EXISTS (SELECT 1 FROM packet_files p WHERE p.run=u.id)")
    known = {f["id"] for f in await db.rows("SELECT id FROM packet_files")}

    def go():
        for f in FOLDER.glob("*.bin"):
            if f.stem.isdigit() and int(f.stem) not in known and f.stat().st_mtime < time.time() - 3600:
                f.unlink(missing_ok=True)

    await asyncio.to_thread(go)
