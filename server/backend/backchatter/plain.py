"""Opened streams as requests and answers: HTTP/1.1 and HTTP/2, otherwise the bytes as they went back and forth."""

import re
import zlib
from bisect import bisect_right

from hpack import Decoder
from hpack.exceptions import HPACKError

from .tls import Part

try:
    import brotli
except ImportError:
    brotli = None

ASKS, SAYS = re.compile(rb"[A-Z]{3,10} \S{1,16000} HTTP/1\.[01]\r\n"), re.compile(rb"HTTP/1\.[01] [0-9]{3}(?:[^0-9\r\n][^\r\n]*)?\r\n")
PREFACE = b"PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n"
UNPACKED, TEXT, HEX = 4 * 1024 * 1024, 256 * 1024, 4096

# What one direction may hold. The other end chooses these bytes, and small ones can stand for a lot.
MESSAGES, LINES = 50_000, 400_000  # requests or answers, and their header lines
BLOCK = 128 * 1024  # one header block of HTTP/2. Servers take 8 to 64 KB
HEADERS = 16 * 1024 * 1024  # all headers of HTTP/2 when unpacked. Each counts 32 bytes more, as in the standard
COPIED = 2**31  # bytes the decoder copies: for each header all that is left of its block
TABLE = 1024 * 1024  # the table of headers both ends keep. Browsers use 64 KB
TURNS = 50_000
ENOUGH = "Too much work to read this connection any further"


class Text:
    """The bytes of one direction up to the first hole, and when each of them came."""

    def __init__(self, parts: list[Part]):
        n = next((i for i, p in enumerate(parts) if p.lost), len(parts))
        self.data, self.rest, self.at, self.us = b"".join(p.data for p in parts[:n]), parts[n:], [], []
        at = 0
        for p in parts[:n]:
            self.at.append(at)
            self.us.append(p.us)
            at += len(p.data)

    def when(self, at: int) -> int | None:
        return self.us[max(0, bisect_right(self.at, at) - 1)] if self.us else None


def unpack(body: bytes, how: str) -> tuple[bytes, str]:
    """Undo a content encoding, up to a limit. Says what it couldn't do."""
    names = [x.strip().lower() for x in how[:200].split(",") if x.strip()]
    if len(names) > 3:
        return body, "Packed too many times"
    for name in reversed(names):
        try:
            if name in ("gzip", "x-gzip", "deflate"):
                try:
                    body = zlib.decompressobj(47).decompress(body, UNPACKED)
                except zlib.error:
                    body = zlib.decompressobj(-15).decompress(body, UNPACKED)
            elif name == "br" and brotli:
                body = brotli.Decompressor().process(body, output_buffer_limit=UNPACKED)
            elif name != "identity":
                return body, f"Still packed with {name[:20]}"
        except Exception:  # noqa: BLE001, each library has its own error, and all mean the same here
            return body, f"Could not be unpacked as {name[:20]}"
    return body, ""


def show(body: bytes, how: str = "") -> dict:
    """Something a page can show: text if it is text, otherwise hex."""
    sent = len(body)
    body, note = unpack(body, how) if body else (body, "")
    out = {"size": sent, "unpacked": len(body), "note": note}
    try:
        text = body[:TEXT].decode()
    except UnicodeDecodeError as e:
        text = body[:e.start].decode() if len(body) > TEXT and e.start > TEXT - 4 else None
    if text is not None and sum(c < " " and c not in "\t\r\n" for c in text[:4000]) * 50 <= len(text[:4000]):
        return out | {"text": text.replace("\0", "\u2400"), "cut": len(body) > TEXT}
    return out | {"hex": body[:HEX].hex(), "cut": len(body) > HEX}


def message(at, heads: list, body: bytes, cut: bool) -> dict:
    return {"at": at, "headers": heads, "body": body, "cut": cut}


def get(heads: list, name: str) -> str:
    return next((v for k, v in heads if k.lower() == name), "")


# HTTP/1.1 ------------------------------------------------------------------------------------


def chunks(data: bytes, at: int) -> tuple[bytes, int, bool]:
    out = bytearray()
    while True:
        end = data.find(b"\r\n", at, at + 200)
        try:
            n = int(data[at:end].split(b";")[0], 16) if end > 0 else -1
        except ValueError:
            n = -1
        if n < 0:
            return bytes(out), len(data), True
        at = end + 2
        if n == 0:
            end = data.find(b"\r\n", at) if data[at:at + 2] == b"\r\n" else data.find(b"\r\n\r\n", at) + 2
            return bytes(out), end + 2 if end > 1 else len(data), end <= 1
        out += data[at:at + n]
        if at + n + 2 > len(data):
            return bytes(out), len(data), True
        at += n + 2


def read1(t: Text, asked: list[dict] | None) -> tuple[list[dict], int, str]:
    """The messages of one direction, where they end, and why if that is too early. Answers need the requests, whose method decides if a body follows."""
    out, at, d = [], 0, t.data
    first_line, n, lines_left = ASKS if asked is None else SAYS, 0, LINES  # n: how many requests have their answer
    while first_line.match(d, at):
        end = d.find(b"\r\n\r\n", at, at + 262_144)
        if end < 0:
            break
        first, *lines = d[at:end].decode("latin1").split("\r\n")
        lines_left -= len(lines)
        if lines_left < 0 or len(out) == MESSAGES:
            return out, at, ENOUGH
        heads = [[k.strip(), v.strip()] for k, _, v in (x.partition(":") for x in lines)]
        start, body, cut, at = at, b"", False, end + 4
        m = {"first": first}
        status = int(first[9:12]) if asked is not None else 0
        method = asked[n]["method"] if asked is not None and n < len(asked) else ""
        if asked is None:
            m |= dict(zip(("method", "path"), first.split(" "), strict=False))
        else:
            m["status"] = status
            n += status >= 200
        over = status == 101 or method == "CONNECT" and status // 100 == 2
        if not (status and status < 200 or status in (204, 304) or method == "HEAD" or over):
            size = get(heads, "content-length")
            if "chunked" in get(heads, "transfer-encoding").lower():
                body, at, cut = chunks(d, at)
            elif size.isdecimal():
                body = d[at:at + int(size[:18])]
                cut, at = len(body) < int(size[:18]), at + len(body)
            elif asked is not None:  # until the connection closes
                body, at = d[at:], len(d)
        out.append(m | message(t.when(start), heads, body, cut))
        if over or asked is None and m["method"] == "CONNECT":
            break
    return out, at, ""


def http1(up: Text, down: Text) -> tuple[list[dict], tuple[int, int], str]:
    asked, a, note = read1(up, None)
    answers, z, late = read1(down, asked)
    final = [x for x in answers if x["status"] >= 200 or x["status"] == 101]
    out = []
    for i in range(max(len(asked), len(final))):
        q, r = asked[i] if i < len(asked) else None, final[i] if i < len(final) else None
        out.append({"at": (q or r)["at"], "method": q and q["method"], "url": q and (get(q["headers"], "host") + q["path"] if q["path"].startswith("/") else q["path"]),
                    "status": r and r["status"], "req": q, "res": r})
    return out, (a, z), note or late


# HTTP/2 --------------------------------------------------------------------------------------


def frames(d: bytes, at: int):
    while at + 9 <= len(d):
        n = int.from_bytes(d[at:at + 3], "big")
        if at + 9 + n > len(d):
            return
        yield at, d[at + 3], d[at + 4], int.from_bytes(d[at + 5:at + 9], "big") & 0x7FFFFFFF, d[at + 9:at + 9 + n]
        at += 9 + n


STATUS = re.compile("[0-9]{3}")


def http2(up: Text, down: Text) -> tuple[list[dict], str]:
    streams: dict[int, dict] = {}
    note = ""
    for side, t, start in (("req", up, len(PREFACE)), ("res", down, 0)):
        decoder = Decoder(max_header_list_size=256 * 1024)
        decoder.max_allowed_table_size = TABLE
        block, size, to, done, pushed, over = [], 0, 0, False, False, False
        unpacked, copied = HEADERS, COPIED
        for at, kind, flags, stream, load in frames(t.data, start):
            if kind in (0, 1, 5) and flags & 8:  # padding
                load = load[1:len(load) - load[0]] if load else load
            if kind == 1 and flags & 32:
                load = load[5:]
            if kind in (1, 5):
                to = stream
                if kind == 5:  # a push: its request comes from the server
                    to, load = int.from_bytes(load[:4], "big") & 0x7FFFFFFF, load[4:]
                block, size, done, pushed, over = [load], len(load), bool(flags & 4), kind == 5, kind == 5 or bool(flags & 1)
            elif kind == 9:
                block.append(load)
                size, done = size + len(load), bool(flags & 4)
            elif kind == 0 and side in streams.get(stream, {}):
                if load:
                    streams[stream][side]["parts"].append(load)
            elif kind == 3 and stream in streams:
                streams[stream]["reset"] = True
            if kind in (0, 1) and flags & 1 and side in streams.get(stream, {}):
                streams[stream][side]["cut"] = False
            if size > BLOCK or kind in (1, 5) and to not in streams and len(streams) >= MESSAGES:
                note = ENOUGH
                break
            if kind not in (1, 5, 9) or not done:
                continue
            try:
                heads = [[bytes(k).decode("latin1"), bytes(v).decode("latin1")] for k, v, *_ in decoder.decode(b"".join(block), raw=True)]
            except (HPACKError, ValueError):  # a number with thousands of digits fails where the library writes its message
                note = f"The headers of what the phone {'sent' if side == 'req' else 'received'} could not be read any further"
                break
            unpacked -= 64 + sum(len(k) + len(v) + 32 for k, v in heads)
            copied -= size * len(heads)
            block, size, done = [], 0, False
            if unpacked < 0 or copied < 0:
                note = ENOUGH
                break
            x, where = streams.setdefault(to, {}), "req" if pushed else side
            if where in x:  # trailers
                x[where]["headers"] += heads
            elif not (where == "res" and get(heads, ":status").startswith("1")):
                x[where] = message(t.when(at), heads, b"", not over) | {"parts": []}
    out = []
    for x in streams.values():
        q, r = x.get("req"), x.get("res")
        for m in (q, r):
            if m:
                m["body"] = b"".join(m.pop("parts"))
        if q or r:
            out.append({"at": (q or r)["at"], "method": q and get(q["headers"], ":method"), "url": q and get(q["headers"], ":authority") + get(q["headers"], ":path"),
                        "status": r and int(s) if STATUS.fullmatch(s := get(r["headers"], ":status") if r else "") else None, "req": q, "res": r, "reset": x.get("reset", False)})
    return sorted(out, key=lambda x: x["at"]), note


# Together ------------------------------------------------------------------------------------


def turns(up: list[Part], down: list[Part]) -> list[dict]:
    """Bytes in the order they went, joined while one side speaks."""
    out: list[dict] = []
    for us, is_up, p in sorted(((p.us, side, p) for side, parts in ((True, up), (False, down)) for p in parts), key=lambda x: x[0]):
        if out and out[-1]["out"] == is_up and not p.lost and len(out[-1]["data"]) < 16_384:
            out[-1]["data"] += p.data
        elif len(out) == TURNS:
            break
        else:
            out.append({"at": us, "out": is_up, "lost": p.lost, "data": bytearray(p.data)})
    return out


def read(up: list[Part], down: list[Part]) -> dict:
    """What a connection said: its protocol, its requests, and the turns that are no requests."""
    a, z = Text(up), Text(down)
    requests, left, note, kind = [], (0, 0), "", "bytes"
    if a.data.startswith(PREFACE):
        kind, (requests, note) = "HTTP/2", http2(a, z)
        left = len(a.data), len(z.data)
    elif ASKS.match(a.data) or SAYS.match(z.data):
        kind, (requests, left, note) = "HTTP/1.1", http1(a, z)
    rest = []
    for t, at in ((a, left[0]), (z, left[1])):
        rest.append(([Part(t.when(at) or 0, t.data[at:])] if t.data[at:] else []) + t.rest)
    if kind == "bytes":
        rest = [up, down]
    went = turns(*rest)
    return {"protocol": kind, "requests": requests, "note": note or (ENOUGH if len(went) == TURNS else ""), "turns": went}
