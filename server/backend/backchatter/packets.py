"""Whole packets for the owner: the packets of one connection, one packet taken apart, pcap files, and what is open now.

What is inside packets opens only for a browser that just proved itself, and over the tunnel only if its owner allowed that.
Nothing here is searched or given to the AI.
"""

import asyncio
import heapq
import ipaddress
import struct
import uuid
from datetime import UTC, datetime

from fastapi import APIRouter, Depends, HTTPException, Query, Request
from fastapi.responses import StreamingResponse
from pydantic import BaseModel, Field

from . import config, db, packet_store
from .auth import proved
from .net import route_of
from .packet_store import PLACE

router = APIRouter(prefix="/api/packets")


async def viewer(request: Request, b: dict = Depends(proved)) -> dict:
    if route_of(request) == "tunnel" and not config.CONTENTS_THROUGH_TUNNEL:
        raise HTTPException(403, "Packets open on your own network only. CONTENTS_THROUGH_TUNNEL=true changes that.")
    return b


# Taking a packet apart -----------------------------------------------------------------

FLAGS = "FIN SYN RST PSH ACK URG ECE CWR".split()
TLS = {20: "Change cipher spec", 21: "Alert", 22: "Handshake", 23: "Application data"}
HELLO = {1: "Client hello", 2: "Server hello", 4: "New session ticket", 11: "Certificate", 12: "Server key exchange", 14: "Server hello done", 16: "Client key exchange"}
VERSIONS = {0x0301: "1.0", 0x0302: "1.1", 0x0303: "1.2", 0x0304: "1.3"}
ICMP = {1: {0: "Echo answer", 3: "Destination unreachable", 8: "Echo request", 11: "Time exceeded"},
        58: {1: "Destination unreachable", 2: "Packet too big", 3: "Time exceeded", 128: "Echo request", 129: "Echo answer", 133: "Router solicitation",
             134: "Router advertisement", 135: "Neighbour solicitation", 136: "Neighbour advertisement"}}
PROTOCOLS = {1: "ICMP", 2: "IGMP", 6: "TCP", 17: "UDP", 47: "GRE", 50: "ESP", 58: "ICMPv6"}
METHODS = (b"GET ", b"POST ", b"PUT ", b"HEAD ", b"DELETE ", b"PATCH ", b"OPTIONS ", b"CONNECT ", b"HTTP/1.")


def tls(p: bytes) -> list[tuple[int, int, str]]:
    """The TLS records that start in these bytes: position, length with its header, name. The last may go on in the next packet."""
    out, at = [], 0
    while len(out) < 100 and at + 5 <= len(p) and p[at] in TLS and p[at + 1] == 3 and p[at + 2] <= 4:
        n = 5 + int.from_bytes(p[at + 3:at + 5], "big")
        # Behind the first change of ciphers even a handshake is encrypted, and its first byte means nothing.
        name = TLS[p[at]]
        if p[at] == 22 and at + 9 <= len(p) and p[at + 5] in HELLO and 4 + int.from_bytes(p[at + 6:at + 9], "big") <= n - 5:
            name = HELLO[p[at + 5]]
        out.append((at, n, name))
        at += n
    return out


def dns(p: bytes) -> str | None:
    """The name a DNS message asks for."""
    try:
        if int.from_bytes(p[4:6], "big") != 1:
            return None
        at, labels = 12, []
        while p[at]:
            if p[at] > 63 or at > 12 + 255:
                return None
            labels.append(p[at + 1:at + 1 + p[at]].decode("ascii"))
            at += 1 + p[at]
        return f"DNS {'answer' if p[2] & 128 else 'question'}, {'.'.join(labels) or 'root'}"
    except (IndexError, UnicodeDecodeError):
        return None


def quic(p: bytes) -> str | None:
    if len(p) > 6 and p[0] & 0xC0 == 0xC0 and p[1:5] in (b"\0\0\0\1", b"\x6b\x33\x43\xcf"):
        kinds = ("Initial", "0-RTT", "Handshake", "Retry")
        return f"QUIC {kinds[(p[0] >> 4 & 3) - (p[1] != 0) & 3]}"
    return None


def parse(b: bytes, full: bool = False) -> dict:
    """Addresses, ports, flags and a short summary. With `full`, every header field too."""
    r = {"proto": "Unknown", "src": None, "dst": None, "sport": None, "dport": None, "flags": [], "summary": "", "start": 0, "layers": []}
    layer = lambda name, at, n, **fields: r["layers"].append({"name": name, "at": at, "n": n, "fields": {k.replace("_", " "): v for k, v in fields.items()}}) if full else None  # noqa: E731
    try:
        if b[0] >> 4 == 4:
            o, total, proto = (b[0] & 15) * 4, int.from_bytes(b[2:4], "big"), b[9]
            src, dst, later = ipaddress.IPv4Address(b[12:16]), ipaddress.IPv4Address(b[16:20]), int.from_bytes(b[6:8], "big") & 0x1FFF
            layer("IPv4", 0, o, From=str(src), To=str(dst), Protocol=PROTOCOLS.get(proto, str(proto)), Length=total, Hops_left=b[8], Id=int.from_bytes(b[4:6], "big"),
                  Flags=", ".join(x for bit, x in ((64, "don't fragment"), (32, "more fragments")) if b[6] & bit) or "none", Fragment_offset=later * 8,
                  Service=f"0x{b[1]:02x}", Checksum=b[10:12].hex(), Options=b[20:o].hex() or None)
        elif b[0] >> 4 == 6:
            o, total, proto, later = 40, 40 + int.from_bytes(b[4:6], "big"), b[6], 0
            src, dst = ipaddress.IPv6Address(b[8:24]), ipaddress.IPv6Address(b[24:40])
            first = proto
            while proto in (0, 43, 44, 60):  # headers between the address and the contents
                n = 8 if proto == 44 else 8 + b[o + 1] * 8
                if proto == 44:
                    later = int.from_bytes(b[o + 2:o + 4], "big") >> 3
                proto, o = b[o], o + n
            layer("IPv6", 0, o, From=str(src), To=str(dst), Protocol=PROTOCOLS.get(proto, str(proto)), Length=total, Hops_left=b[7],
                  Service=f"0x{int.from_bytes(b[:2], 'big') >> 4 & 255:02x}", Flow_label=f"0x{int.from_bytes(b[1:4], 'big') & 0xFFFFF:05x}", Extra_headers=o - 40 if first != proto else None)
        else:
            r["summary"] = "Not an IP packet"
            return r
        r |= {"src": str(src), "dst": str(dst), "proto": PROTOCOLS.get(proto, f"IP {proto}"), "start": min(o, len(b))}
        if later:
            r["summary"] = "A later fragment"
            return r
        if proto == 6:
            sport, dport, seq, ack, off, bits, window, check, urgent = struct.unpack_from(">HHIIBBHHH", b, o)
            n = (off >> 4) * 4
            r |= {"sport": sport, "dport": dport, "flags": [x for i, x in enumerate(FLAGS) if bits >> i & 1]}
            layer("TCP", o, n, From_port=sport, To_port=dport, Sequence=seq, Acknowledged=ack if bits & 16 else None, Flags=" ".join(r["flags"]) or "none", Window=window,
                  Checksum=f"{check:04x}", Urgent=urgent or None, Options=options(b[o + 20:o + n]) or None)
            o += n
        elif proto == 17:
            sport, dport, length, check = struct.unpack_from(">HHHH", b, o)
            r |= {"sport": sport, "dport": dport}
            layer("UDP", o, 8, From_port=sport, To_port=dport, Length=length, Checksum=f"{check:04x}")
            o += 8
        elif proto in ICMP:
            r["summary"] = ICMP[proto].get(b[o], f"Type {b[o]}")
            layer(PROTOCOLS[proto], o, 8, Type=f"{b[o]}, {r['summary'].lower()}", Code=b[o + 1], Checksum=b[o + 2:o + 4].hex())
            r["start"] = min(o + 8, len(b))
            return r
        else:
            return r
        r["start"] = min(o, len(b))
        p, size = b[o:total], max(0, total - o)
        found = tls(p) if proto == 6 else []
        for at, n, name in found:
            layer("TLS record", o + at, min(n, len(p) - at), Kind=name, Type=TLS[p[at]], Version_field=VERSIONS.get(int.from_bytes(p[at + 1:at + 3], "big"), p[at + 1:at + 3].hex()),
                  Length=n - 5, Goes_on="in the next packets" if at + n > len(p) else None)
        if found:
            r["summary"] = "TLS " + ", ".join(dict.fromkeys(x[2].lower() for x in found))
        elif proto == 17 and 53 in (sport, dport) and dns(p):
            r["summary"] = dns(p)
        elif proto == 17 and quic(p):
            r["summary"] = quic(p)
        elif p.startswith(METHODS):
            r["summary"] = p[:120].split(b"\r\n")[0].decode("latin1")
        elif size:
            r["summary"] = f"{size:,} bytes"
        elif proto == 6:
            s = set(r["flags"])
            r["summary"] = next((t for need, t in (({"SYN", "ACK"}, "Accepts the connection"), ({"SYN"}, "Opens the connection"), ({"RST"}, "Cuts the connection"),
                                                   ({"FIN"}, "Closes its side"), ({"ACK"}, "Received")) if need <= s), "Empty")
    except (IndexError, struct.error, ValueError):
        r["summary"] = r["summary"] or "Cut short"
    return r


def options(b: bytes) -> str:
    """TCP options in words."""
    out, at = [], 0
    while at < len(b) and b[at]:
        if b[at] == 1:
            at += 1
            continue
        n = b[at + 1]
        if n < 2:
            break
        v = b[at + 2:at + n]
        out.append({2: f"largest segment {int.from_bytes(v, 'big')}", 3: f"window scale {int.from_bytes(v, 'big')}", 4: "selective answers allowed", 5: "selective answers",
                    8: "timestamps"}.get(b[at], f"option {b[at]}"))
        at += n
    return ", ".join(out)


def phone_side(p: dict, server: str | None) -> tuple:
    """Which end of a connection is the phone. The record names the server. Before it arrives, the first packet tells."""
    a, z = (p["src"], p["sport"]), (p["dst"], p["dport"])
    if p["src"] is None:
        return a
    if server and server in (p["src"], p["dst"]) and p["src"] != p["dst"]:
        return z if server == p["src"] else a
    if "SYN" in p["flags"]:
        return z if "ACK" in p["flags"] else a
    home = [ipaddress.ip_address(x[0]).is_private for x in (a, z)]
    if home[0] != home[1]:
        return a if home[0] else z
    return z if (p["sport"] or 0) < (p["dport"] or 0) else a


# One connection --------------------------------------------------------------------------


async def flows_of(record: uuid.UUID) -> list[dict]:
    return await db.rows("SELECT f.*, r.device, r.got, x.body->>'ip' AS server, x.id IS NOT NULL AS ended FROM packet_flows f JOIN packet_runs r ON r.id=f.run "
                         "LEFT JOIN records x ON x.id=f.record AND x.device=r.device WHERE f.record=%s ORDER BY f.run", record)


@router.get("/flows/{record}")
async def about(record: uuid.UUID):
    """Counts only. `stored` is what hasn't been deleted yet."""
    found = await flows_of(record)
    runs, ns = [f["run"] for f in found], [f["n"] for f in found]
    left = await db.row("SELECT coalesce(sum(c.packets),0) AS n FROM packet_chunks c JOIN unnest(%s::int[],%s::bigint[]) AS x(run,flow) ON c.run=x.run AND c.flow=x.flow", runs, ns)
    f = found[0] if found else {}
    return {"packets": sum(x["packets"] for x in found), "bytes": sum(x["bytes"] for x in found), "stored": int(left["n"]), "app": f.get("app"), "host": f.get("host"),
            "device": f.get("device"), "first": min((x["first_us"] for x in found if x["first_us"]), default=None), "last": max((x["last_us"] or 0 for x in found), default=None),
            "ended": any(x["ended"] for x in found),
            # A message in the middle has not come yet
            "waiting": any(len(x["got"]) > 1 or packet_store.have(x["got"]) == 0 for x in found)}


def mark(text: str | None) -> tuple[int, int, int, int] | None:
    """A packet's id: run, connection, message, and its place in the chunk."""
    if not text:
        return None
    try:
        a, b, c, d = (int(x) for x in text.split("."))
        if 0 <= a < 2**31 and 0 <= b < 2**32 and 0 <= c < 2**31 and 0 <= d < 2**31:
            return a, b, c, d
    except ValueError:
        pass
    raise HTTPException(400, "Wrong page marker")


async def take(chunks: list[dict]) -> list[bytes]:
    try:
        return await packet_store.read(chunks)
    except packet_store.Damaged as e:
        raise HTTPException(409, f"{e}") from e


OF = "JOIN unnest(%s::int[],%s::bigint[]) AS x(run,flow) ON c.run=x.run AND c.flow=x.flow"


@router.get("/flows/{record}/list")
async def packets(record: uuid.UUID, after: str | None = None, before: str | None = None, end: bool = False, limit: int = Query(200, ge=1, le=1000), b=Depends(viewer)):
    """A page of packets, oldest first. `after` and `before` take a packet's id, `end` gives the last page."""
    found = await flows_of(record)
    own = [[f["run"] for f in found], [f["n"] for f in found]]
    at, back = mark(after or before), bool(before or end) and not after
    order, side_of = ("DESC", "<=") if back else ("ASC", ">=")
    near = await db.rows(f"SELECT c.run,c.seq,c.packets FROM packet_chunks c {OF} {f'WHERE (c.run,c.seq) {side_of} (%s,%s)' if at else ''} "
                         f"ORDER BY c.run {order}, c.seq {order} LIMIT %s", *own, *((at[0], at[2]) if at else ()), limit + 2)
    # As many chunks as hold one packet more than asked for. The marker's own chunk may have nothing left to give.
    need, pages = limit + 1, []
    for c in near:
        pages.append(c)
        need -= 0 if at and (c["run"], c["seq"]) == (at[0], at[2]) else c["packets"]
        if need <= 0:
            break
    chunks = await db.rows(PLACE + f"{OF} JOIN unnest(%s::int[],%s::int[]) AS y(run,seq) ON c.run=y.run AND c.seq=y.seq ORDER BY c.run,c.seq", *own,
                           [c["run"] for c in pages], [c["seq"] for c in pages])
    got = []
    for i in range(0, len(chunks), 8):  # a few at a time, a chunk can be 1 MB
        for c, plain in zip(chunks[i:i + 8], await take(chunks[i:i + 8]), strict=True):
            for k, (us, real, data) in enumerate(packet_store.packets(plain)):
                place, edge = (c["run"], c["seq"], k), at and (at[0], at[2], at[3])
                if not edge or (place < edge if back else place > edge):
                    got.append((place, c["flow"], us, real, data))
        got = got[-limit - 1:] if back else got[:limit + 1]
    more = len(got) > limit
    page = got[-limit:] if back else got[:limit]
    if not page:
        return {"packets": [], "gaps": [], "more": False}
    first = await take(await db.rows(PLACE + f"{OF} ORDER BY c.run,c.seq LIMIT 1", *own))
    opening = next((parse(x[2]) for x in packet_store.packets(first[0])), None) if first else None
    phone = phone_side(opening, found[0]["server"]) if opening else None
    out = []
    for (run, seq, k), flow, us, real, data in page:
        p = parse(data)
        out.append({"id": f"{run}.{flow}.{seq}.{k}", "at": us, "length": real, "kept": len(data), "out": (p["src"], p["sport"]) == phone, "proto": p["proto"],
                    "flags": p["flags"], "summary": p["summary"]})
    # What the phone dropped between two messages is shown before the next packet of this connection.
    low = got[0][0][:2] if back and more else (at[0], at[2]) if at and not back else page[0][0][:2]
    gaps: dict[str, int] = {}
    for g in await db.rows("SELECT run,seq,lost FROM packet_gaps WHERE run=ANY(%s) AND (run,seq)>(%s,%s) AND (run,seq)<=(%s,%s)", own[0], *low, *page[-1][0][:2]):
        ident = next(o["id"] for o, x in zip(out, page, strict=True) if x[0][:2] >= (g["run"], g["seq"]))
        gaps[ident] = gaps.get(ident, 0) + g["lost"]
    return {"packets": out, "gaps": [{"before": k, "lost": n} for k, n in gaps.items()], "more": more}


@router.get("/one/{ident}")
async def one(ident: str, b=Depends(viewer)):
    """One packet: its bytes as hex, and its headers field by field."""
    run, flow, seq, k = mark(ident)
    c = await db.rows(PLACE + "WHERE c.run=%s AND c.flow=%s AND c.seq=%s", run, flow, seq)
    got = next((x for i, x in enumerate(packet_store.packets((await take(c))[0])) if i == k), None) if c else None
    if not got:
        raise HTTPException(404, "This packet is not stored any more")
    us, real, data = got
    p = parse(data, full=True)
    return {"id": ident, "at": us, "length": real, "kept": len(data), "hex": data.hex(), "start": p["start"], "proto": p["proto"], "summary": p["summary"], "layers": p["layers"]}


# pcap ---------------------------------------------------------------------------------------

downloads = asyncio.Semaphore(4)  # each holds a database connection


def us(t: datetime) -> int:
    return int((t if t.tzinfo else t.replace(tzinfo=UTC)).timestamp() * 1e6)


# The two things a download can hold, each as one fixed text. What someone asks for only ever arrives as a parameter.
SPAN = "WHERE c.last_us>=%s AND c.first_us<%s AND (%s::text IS NULL OR r.device=%s)"
WHAT = {"one": f"{OF} {SPAN}", "time": f"JOIN packet_files p ON p.id=c.file AND p.last_us>=%s AND p.first_us<%s {SPAN}"}
SAVE = {k: f"{PLACE}{v} ORDER BY c.first_us, c.run, c.seq, c.flow" for k, v in WHAT.items()}


@router.get("/pcap")
async def pcap(record: uuid.UUID | None = None, since: datetime | None = None, until: datetime | None = None, device: str | None = None, keys: bool = True, check: bool = False, b=Depends(viewer)):
    """One connection, or everything between two times. `check` only says how much it would be. With `keys`, the secrets
    that open the connections go into the file, which then is a pcapng, and Wireshark shows it decrypted."""
    if record:
        found = await flows_of(record)
        what, args = "one", [[f["run"] for f in found], [f["n"] for f in found]]
        low, high, name = 0, 2**63 - 1, str(record)
    elif since and until:
        low, high = us(since), us(until)
        what, args = "time", [low, high]
        name = f"{since:%Y-%m-%d_%H%M}"
    else:
        raise HTTPException(400, "Choose a connection or a time")
    args += [low, high, device, device]
    n = await db.row(f"SELECT coalesce(sum(c.packets),0)::bigint AS packets, coalesce(sum(c.size-{packet_store.OVERHEAD}-c.packets*4),0)::bigint AS bytes "
                     f"FROM packet_chunks c JOIN packet_runs r ON r.id=c.run {WHAT[what]}", *args)
    if not n["packets"]:
        raise HTTPException(404, "No packets are stored for this")
    secrets = {}
    if keys:
        known = await db.rows(f"SELECT DISTINCT t.random FROM packet_chunks c JOIN packet_runs r ON r.id=c.run JOIN packet_tls t ON t.run=c.run AND t.n=c.flow {WHAT[what]} "
                              "AND EXISTS (SELECT 1 FROM packet_keys k WHERE k.random=t.random)", *args)
        secrets = await packet_store.keys_of([bytes(k["random"]) for k in known])
    if check:
        return n | {"keys": len(secrets)}
    await db.audit(b["name"], "Downloaded packets with their keys" if secrets else "Downloaded packets", **({"record": str(record)} if record else {"since": since.isoformat(), "until": until.isoformat()}), **({"device": device} if device else {}))

    async def stream():
        # Chunks come by their first packet. A packet goes out once no later chunk can hold an earlier one.
        line = ng_line if secrets else pcap_line
        yield ng_start(packet_store.write_log(secrets).encode()) if secrets else struct.pack("<IHHiIII", 0xA1B2C3D4, 2, 4, 0, 0, 262_144, 101)
        heap, count = [], 0
        async with downloads, db.pool.connection() as c, c.cursor(name="pcap") as cur:
            await cur.execute(SAVE[what], args)
            while some := await cur.fetchmany(64):
                for i in range(0, len(some), 8):
                    part = some[i:i + 8]
                    out = []
                    for k, plain in zip(part, await packet_store.read(part), strict=True):
                        while heap and heap[0][0] < k["first_us"]:
                            out.append(line(heapq.heappop(heap)))
                        for t, real, data in packet_store.packets(plain):
                            if low <= t < high:
                                count += 1
                                heapq.heappush(heap, (t, count, real, data))
                    if out:
                        yield b"".join(out)
        while heap:
            yield b"".join(line(heapq.heappop(heap)) for _ in range(min(512, len(heap))))

    return StreamingResponse(stream(), media_type="application/vnd.tcpdump.pcap", headers={"Content-Disposition": f'attachment; filename="packets-{name}.pcap{"ng" if secrets else ""}"', "Cache-Control": "no-store"})


def pcap_line(x: tuple) -> bytes:
    t, _, real, data = x
    return struct.pack("<IIII", t // 1_000_000 & 0xFFFFFFFF, t % 1_000_000, len(data), real) + data


def block(kind: int, body: bytes) -> bytes:
    body += bytes(-len(body) % 4)
    size = struct.pack("<I", len(body) + 12)
    return struct.pack("<I", kind) + size + body + size


def ng_start(log: bytes) -> bytes:
    """A pcapng's header, its one interface, and a Decryption Secrets Block with the key log."""
    return (block(0x0A0D0D0A, struct.pack("<IHHq", 0x1A2B3C4D, 1, 0, -1)) + block(1, struct.pack("<HHI", 101, 0, 262_144))
            + block(10, struct.pack("<II", 0x544C534B, len(log)) + log))


def ng_line(x: tuple) -> bytes:
    t, _, real, data = x
    return block(6, struct.pack("<IIIII", 0, t >> 32, t & 0xFFFFFFFF, len(data), real) + data)


# Now, and how much is kept ----------------------------------------------------------------------


@router.get("/open")
async def open_now(device: str | None = None):
    """Connections whose record hasn't come and that moved in the last 10 minutes. Counts only."""
    return await db.rows(
        f"""SELECT f.record AS id, r.device, f.app, f.host, f.packets, f.bytes, f.first_us AS first, f.last_us AS last
            FROM packet_runs r JOIN packet_flows f ON f.run=r.id WHERE r.seen > now()-interval '10 minutes' AND f.record IS NOT NULL {'AND r.device=%s' if device else ''}
              AND f.last_us > extract(epoch FROM now()-interval '10 minutes')*1000000 AND NOT EXISTS (SELECT 1 FROM records x WHERE x.id=f.record)
            ORDER BY f.first_us DESC, f.record LIMIT 200""", *([device] if device else []))


@router.get("/storage")
async def storage():
    n = await db.row("SELECT coalesce(sum(size),0)::bigint AS used, coalesce(sum(size) FILTER (WHERE kept),0)::bigint AS evidence, min(first_us) AS oldest FROM packet_files")
    most = await packet_store.limits()
    return {**most, **n, "room": await packet_store.room(most["bytes"], n["used"]), "full": bool(await db.redis.exists("packets:full"))}


class Keep(BaseModel):
    days: int = Field(ge=1, le=365)
    bytes: int = Field(ge=1_000_000_000, le=10_000_000_000_000)


@router.put("/storage")
async def change_storage(k: Keep, b=Depends(proved)):
    await db.set_setting("packets", k.model_dump())
    await db.redis.delete("packets:full")
    await db.audit(b["name"], "Changed how long packets are kept", **k.model_dump())
    return {"ok": True}
