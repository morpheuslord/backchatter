"""Stored packets back into streams, and TLS 1.2 and 1.3 opened with the secrets of a key log. No network, no database.

Each side of a connection is put together from its packets, then read record by record. Where packets are missing, the next
record is found again and its number tried out, which works because every record proves itself.

A hostile site chooses what is read here, so whatever it could make expensive has a limit, and what was read until then is
kept. `opener` runs this in a process of its own, for what these limits miss.
"""

import bisect
import hmac
import re
import struct
from dataclasses import dataclass, field

from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
from cryptography.hazmat.primitives.ciphers.aead import AESGCM, ChaCha20Poly1305
from cryptography.hazmat.primitives.kdf.hkdf import HKDFExpand

HEAD = struct.Struct("<IQII")  # connection, microseconds since 1970, real length, length kept
HELLO = 1024 * 1024  # both hellos fit in far less
RECORDS = 500_000  # of one connection
RENEWED = 1000  # times one side may change its key. A large download does it a few times
PASSED = 2000  # records one side may send before the one its key opens: early data, or a handshake without keys
TRIED = 256 * 1024 * 1024  # bytes put through a cipher to find the way again after gaps, in one connection
TRY = 1024  # what a try costs besides its bytes
ENOUGH = "Too much work to open this connection. What was read before that is shown."


def unpack(plain: bytes):
    """Time, real length and bytes of each packet in stored chunks."""
    at = 0
    while at < len(plain):
        _, us, real, kept = HEAD.unpack_from(plain, at)
        at += HEAD.size
        yield us, real, plain[at:at + kept]
        at += kept


# Streams ---------------------------------------------------------------------------------


def segment(b: bytes) -> tuple | None:
    """Protocol, sender, receiver, sequence, acknowledged, flags, contents, and how long the contents really were."""
    try:
        if b[0] >> 4 == 4:
            o, total, proto = (b[0] & 15) * 4, int.from_bytes(b[2:4], "big") or len(b), b[9]
            a, z = b[12:16], b[16:20]
            if int.from_bytes(b[6:8], "big") & 0x3FFF:
                return None
        elif b[0] >> 4 == 6:
            o, total, proto, a, z = 40, 40 + int.from_bytes(b[4:6], "big"), b[6], b[8:24], b[24:40]
            while proto in (0, 43, 60):
                proto, o = b[o], o + 8 + b[o + 1] * 8
        else:
            return None
        if proto == 17:
            return 17, a + b[o:o + 2], z + b[o + 2:o + 4], 0, 0, 0, b[o + 8:total], total - o - 8
        if proto != 6:
            return proto, a, z, 0, 0, 0, b[o:total], total - o
        sport, dport, seq, ack, off, flags = struct.unpack_from(">2s2sIIBB", b, o)
        n = o + (off >> 4) * 4
        return 6, a + sport, z + dport, seq, ack, flags, b[n:total], max(0, total - n)
    except (IndexError, struct.error):
        return None


@dataclass
class Piece:
    """Bytes without a hole, and when each part of them came."""

    start: int
    data: bytearray
    at: list[int] = field(default_factory=list)
    us: list[int] = field(default_factory=list)

    def when(self, offset: int) -> int:
        return self.us[max(0, bisect.bisect_right(self.at, offset) - 1)]


class Side:
    """What one end sent."""

    def __init__(self):
        self.base: int | None = None
        self.opened = False  # its SYN was seen, so nothing is missing at the start
        self.parts: list[tuple[int, int, bytes]] = []
        self.confirmed = self.fin = None

    def add(self, seq: int, flags: int, us: int, data: bytes, size: int) -> None:
        if flags & 2:
            self.base, self.opened, seq = (seq + 1) & 0xFFFFFFFF, True, seq + 1
        elif self.base is None:
            self.base = seq
        at = (seq - self.base + 2**31) % 2**32 - 2**31
        if data:
            self.parts.append((at, us, data))
        if flags & 1:
            self.fin = at + size

    def heard(self, ack: int) -> None:
        """The other end confirms everything before this, so that much was sent, stored or not."""
        if self.base is not None:
            at = (ack - self.base + 2**31) % 2**32 - 2**31
            self.confirmed = max(self.confirmed or 0, at)

    def pieces(self) -> list[Piece]:
        out: list[Piece] = []
        for at, us, data in sorted(self.parts, key=lambda p: p[0]):
            if self.opened and at < 0:  # a probe that only keeps the connection alive
                data, at = data[-at:], 0
            last = out[-1] if out else None
            end = last.start + len(last.data) if last else None
            if last and at < end:
                data, at = data[end - at:], end
            if not data:
                continue
            if not last or at > end:
                last = Piece(at, bytearray())
                out.append(last)
            last.at.append(len(last.data))
            last.us.append(us)
            last.data += data
        return out

    def tail(self, pieces: list[Piece]) -> int:
        """How many bytes at the end were sent but not stored."""
        end = pieces[-1].start + len(pieces[-1].data) if pieces else 0
        sent = self.fin if self.fin is not None else (self.confirmed or 0) - 1  # a FIN that wasn't stored counts as one
        return max(0, sent - end)


@dataclass
class Talk:
    """A connection's two sides. `up` is what the client sent."""

    up: Side
    down: Side
    proto: int
    ends: tuple[bytes, bytes]


def talk(packets) -> Talk | None:
    """Put the first TCP connection in these packets together. Without one, say which protocol it was."""
    sides: dict[bytes, Side] = {}
    ends = client = other = None
    for us, _, data in packets:
        s = segment(data)
        if not s:
            continue
        proto, a, z, seq, ack, flags, load, size = s
        if flags & 4 and not load:  # a reset may carry any number
            continue
        if proto != 6:
            other = other or Talk(Side(), Side(), proto, (a, z))
            other.up.parts.append((len(other.up.parts), us, load))
            continue
        if not ends:
            ends = {a, z}
            sides = {a: Side(), z: Side()}
        elif {a, z} != ends:
            continue
        sides[a].add(seq, flags, us, load, size)
        if flags & 16:
            sides[z].heard(ack)
        if flags & 2:
            client = z if flags & 16 else a
        elif not client and load[:2] == b"\x16\x03" and load[5:6] in (b"\1", b"\2"):
            client = a if load[5] == 1 else z
    if not ends:
        return other
    if not client:  # the higher port is the one that called
        client = max(ends, key=lambda e: e[-2:])
    server = next((e for e in ends if e != client), client)
    return Talk(sides[client], sides[server], 6, (client, server))


# Hellos ------------------------------------------------------------------------------------

UNSEEN = re.compile(r"[^!-~]")  # no name has these, and the database takes no zero byte
RETRY = bytes.fromhex("cf21ad74e59a6111be1d8c021e65b891c2a211167abb8c5e079e09e2c8a8339c")


@dataclass
class Hello:
    random: bytes
    suite: int = 0
    version: int = 0x0303
    name: str | None = None
    early: bool = False
    etm: bool = False
    squeezed: bool = False


def records(data, at: int = 0):
    """Position, type and contents of each whole record."""
    while at + 5 <= len(data):
        n = int.from_bytes(data[at + 3:at + 5], "big")
        if data[at] not in (20, 21, 22, 23) or data[at + 1] != 3 or n > 16384 + 2048:
            raise ValueError("not a TLS record")
        if at + 5 + n > len(data):
            return
        yield at, data[at], bytes(data[at:at + 5]), bytes(data[at + 5:at + 5 + n])
        at += 5 + n


def messages(buffer: bytearray):
    """Take whole handshake messages out of a buffer."""
    while len(buffer) >= 4 and len(buffer) >= (n := 4 + int.from_bytes(buffer[1:4], "big")):
        yield buffer[0], bytes(buffer[4:n])
        del buffer[:n]


def hello(kind: int, b: bytes) -> Hello:
    at = 35 + b[34]
    if kind == 1:
        h = Hello(b[2:34])
        at += 2 + int.from_bytes(b[at:at + 2], "big")
        at += 1 + b[at]
    else:
        h = Hello(b[2:34], int.from_bytes(b[at:at + 2], "big"), int.from_bytes(b[:2], "big"), squeezed=b[at + 2] != 0)
        at += 3
    end = at + 2 + int.from_bytes(b[at:at + 2], "big")
    at += 2
    while at + 4 <= min(end, len(b)):
        x, n = struct.unpack_from(">HH", b, at)
        v = b[at + 4:at + 4 + n]
        if x == 0 and kind == 1 and n > 5:
            h.name = UNSEEN.sub("?", v[5:5 + min(253, int.from_bytes(v[3:5], "big"))].decode("latin1")).lower()
        elif x == 42:
            h.early = True
        elif x == 43 and kind == 2:
            h.version = int.from_bytes(v, "big")
        elif x == 22:
            h.etm = True
        at += 4 + n
    return h


def first_hello(data, kind: int) -> Hello | None:
    """The hello at the start of a stream. None when there is more to come, ValueError when it is something else."""
    buffer = bytearray()
    for _, t, _, body in records(data[:HELLO]):
        if t != 22:
            if t == 20:  # may stand between a request to try again and the hello that follows
                continue
            raise ValueError("no hello")
        buffer += body
        for k, m in messages(buffer):
            if k != kind:
                raise ValueError("no hello")
            try:
                h = hello(k, m)
            except (IndexError, struct.error) as e:
                raise ValueError("no hello") from e
            if h.random != RETRY:
                return h
    return None


def look(packets) -> tuple[str, str, bytes | None, str | None, bool]:
    """State, reason, client random, server name from a connection's first packets, and whether more of them could change that."""
    t = talk(packets)
    if not t:
        return "other", "No TCP or UDP", None, None, False
    if t.proto == 17:
        quic = any(len(d) > 6 and d[0] & 0xC0 == 0xC0 and d[1:5] in (b"\0\0\0\1", b"\x6b\x33\x43\xcf") for _, _, d in t.up.parts)
        if quic or b"\x01\xbb" in (t.ends[0][-2:], t.ends[1][-2:]):
            return "quic", "QUIC can’t be decrypted here. Wireshark can, with the pcap and your key log.", None, None, False
    if t.proto != 6:
        return "other", "", None, None, False
    sides = [(s, s.pieces()) for s in (t.up, t.down)]
    up = sides[0][1]
    if up and (up[0].start == 0 or not t.up.opened):
        start = bytes(up[0].data[:3])
        if start[:1] == b"\x16" and (len(start) < 2 or start[1] == 3):
            try:
                if h := first_hello(up[0].data, 1):
                    return "missing", "", h.random, h.name, False
            except ValueError:
                return ("other" if t.up.opened else "nostart"), "", None, None, False
            return "nostart", "Part of the client hello is missing", None, None, True
        if t.up.opened:
            return "other", "", None, None, False
    if any(d[:1] in (b"\x14", b"\x15", b"\x16", b"\x17") and d[1:2] == b"\3" for s, _ in sides for _, _, d in s.parts):
        return "nostart", "The connection was open before its packets were recorded" if not t.up.opened else "Its first packets are missing", None, None, t.up.opened
    return "other", "" if up or sides[1][1] else "Nothing was sent", None, None, True


# Opening records -----------------------------------------------------------------------------

SHA1, SHA256, SHA384 = hashes.SHA1, hashes.SHA256, hashes.SHA384
SUITES13 = {0x1301: ("AES-128-GCM", AESGCM, 16, SHA256), 0x1302: ("AES-256-GCM", AESGCM, 32, SHA384), 0x1303: ("ChaCha20-Poly1305", ChaCha20Poly1305, 32, SHA256)}
GCM = {**dict.fromkeys((0x9C, 0x9E, 0xC02B, 0xC02F), (16, SHA256)), **dict.fromkeys((0x9D, 0x9F, 0xC02C, 0xC030), (32, SHA384))}
CHACHA = (0xCCA8, 0xCCA9, 0xCCAA)
CBC = {**dict.fromkeys((0x2F, 0x33, 0xC009, 0xC013), (16, SHA1, SHA256)), **dict.fromkeys((0x35, 0x39, 0xC00A, 0xC014), (32, SHA1, SHA256)),
       **dict.fromkeys((0x3C, 0x67, 0xC023, 0xC027), (16, SHA256, SHA256)), **dict.fromkeys((0x3D, 0x6B), (32, SHA256, SHA256)),
       **dict.fromkeys((0xC024, 0xC028), (32, SHA384, SHA384))}


def suite_name(version: int, suite: int) -> str:
    if version == 0x0304:
        return SUITES13[suite][0] if suite in SUITES13 else f"0x{suite:04x}"
    if suite in GCM:
        return f"AES-{GCM[suite][0] * 8}-GCM"
    return "ChaCha20-Poly1305" if suite in CHACHA else f"AES-{CBC[suite][0] * 8}-CBC" if suite in CBC else f"0x{suite:04x}"


def grow(secret: bytes, label: str, n: int, algorithm) -> bytes:
    text = b"tls13 " + label.encode()
    return HKDFExpand(algorithm(), n, struct.pack(">HB", n, len(text)) + text + b"\0").derive(secret)


def xor(iv: bytes, seq: int) -> bytes:
    return (int.from_bytes(iv, "big") ^ seq).to_bytes(12, "big")


class Key13:
    def __init__(self, secret: bytes, suite: int):
        _, kind, n, self.algorithm = SUITES13[suite]
        self.secret, self.suite = secret, suite
        self.aead, self.iv = kind(grow(secret, "key", n, self.algorithm)), grow(secret, "iv", 12, self.algorithm)

    def open(self, seq: int, head: bytes, body: bytes) -> tuple[int, bytes] | None:
        try:
            plain = self.aead.decrypt(xor(self.iv, seq), body, head).rstrip(b"\0")
        except (InvalidTag, ValueError):
            return None
        return (plain[-1], plain[:-1]) if plain else None

    def next(self) -> "Key13":
        return Key13(grow(self.secret, "traffic upd", self.algorithm.digest_size, self.algorithm), self.suite)


def spread(secret: bytes, label: bytes, seed: bytes, n: int, algorithm) -> bytes:
    """The PRF of TLS 1.2."""
    name, out, a = algorithm.name, b"", label + seed
    while len(out) < n:
        a = hmac.digest(secret, a, name)
        out += hmac.digest(secret, a + label + seed, name)
    return out[:n]


class Key12:
    def __init__(self, master: bytes, suite: int, client: bytes, server: bytes, up: bool, etm: bool):
        self.etm, self.mac = etm, None
        size, mac, prf, iv = (32, 0, SHA256, 12) if suite in CHACHA else (GCM[suite][0], 0, GCM[suite][1], 4) if suite in GCM else (CBC[suite][0], CBC[suite][1].digest_size, CBC[suite][2], 0)
        block = spread(master, b"key expansion", server + client, 2 * (mac + size + iv), prf)
        part = lambda at, n: block[at + (0 if up else n):][:n]  # noqa: E731
        self.key, self.iv = part(2 * mac, size), part(2 * (mac + size), iv)
        if mac:
            self.mac, self.mac_name = part(0, mac), CBC[suite][1].name
        else:
            self.aead = (ChaCha20Poly1305 if suite in CHACHA else AESGCM)(self.key)

    def open(self, seq: int, head: bytes, body: bytes) -> tuple[int, bytes] | None:
        bound = lambda n: seq.to_bytes(8, "big") + head[:3] + n.to_bytes(2, "big")  # noqa: E731
        try:
            if self.mac:
                return self._cbc(bound, body, head[0])
            if len(self.iv) == 4:
                return head[0], self.aead.decrypt(self.iv + body[:8], body[8:], bound(len(body) - 24))
            return head[0], self.aead.decrypt(xor(self.iv, seq), body, bound(len(body) - 16))
        except (InvalidTag, ValueError, OverflowError):
            return None

    def _cbc(self, bound, body: bytes, kind: int) -> tuple[int, bytes] | None:
        """TLS 1.2 has suites with CBC, so recordings hold it. Nothing leaves here before the record's MAC was right."""
        n = len(self.mac)
        if self.etm:
            body, tag = body[:-n], body[-n:]
            if not hmac.compare_digest(hmac.digest(self.mac, bound(len(body)) + body, self.mac_name), tag):
                return None
        if len(body) < 32:
            return None
        d = Cipher(algorithms.AES(self.key), modes.CBC(body[:16])).decryptor()
        plain = d.update(body[16:]) + d.finalize()
        plain = plain[:-1 - plain[-1]]
        if self.etm:
            return kind, plain
        plain, tag = plain[:-n], plain[-n:]
        right = hmac.HMAC(self.mac, bound(len(plain)) + plain, self.mac_name).digest()
        return (kind, plain) if hmac.compare_digest(right, tag) else None


@dataclass(slots=True)
class Part:
    """Opened bytes of one record. `lost` tells what is missing in front of it: a number of bytes, or -1 for a record that didn't open."""

    us: int
    data: bytes
    lost: int = 0


@dataclass
class Opened:
    state: str
    why: str = ""
    version: str = ""
    cipher: str = ""
    up: list[Part] = field(default_factory=list)
    down: list[Part] = field(default_factory=list)


class TooMuch(Exception):
    """This connection takes more work than any honest one."""


class Budget:
    """The work one connection may cause, both directions together."""

    def __init__(self):
        self.records, self.tried = RECORDS, TRIED

    def record(self) -> None:
        self.records -= 1
        if self.records < 0:
            raise TooMuch

    def attempt(self, size: int) -> None:
        self.tried -= size + TRY
        if self.tried < 0:
            raise TooMuch


RESUME = re.compile(rb"[\x15-\x17]\x03\x03")


class Reader:
    """Opens one direction. `later` is the key that follows the handshake in TLS 1.3."""

    def __init__(self, budget: Budget, version: int, key, later=None, early: bool = False, logged=None):
        self.budget = budget
        self.v13, self.key, self.later, self.early = version == 0x0304, key, later, early
        self.logged = logged or (lambda n: None)
        self.on = self.v13  # TLS 1.2 starts to encrypt after a change cipher spec
        self.seq = self.count = self.generation = self.bad = self.lost = self.skipped = 0
        self.buffer, self.out, self.stop, self.fault = bytearray(), [], "", ""
        if self.v13 and not key:
            self.key, self.later, self.early = later, None, True  # no handshake keys: pass over records until the next key fits

    def run(self, pieces: list[Piece]) -> None:
        end = done = 0  # where the stored bytes end, and where the last record did
        for p in pieces:
            at = 0
            if p.start > end:
                self.lost += p.start - end
                found = self.again(p, p.start - done)
                if found is None:
                    end = p.start + len(p.data)
                    continue
                at = found
                self.hole = p.start - done
            try:
                for where, kind, head, body in records(p.data, at):
                    self.budget.record()
                    self.take(kind, head, body, p.when(where))
                    done = p.start + where + 5 + len(body)
                    if self.stop:
                        return
            except ValueError:
                self.stop = self.fault = "The stream stops being TLS"
                return
            end = p.start + len(p.data)

    hole = 0

    def again(self, p: Piece, gap: int) -> int | None:
        """Where the records go on after a gap, found by trying record numbers until one opens."""
        if not self.key:
            return None
        tries = min(gap // 22 + 2, 5000)
        for found in RESUME.finditer(p.data, 0, 20_000):
            at = found.start()
            self.budget.attempt(0)
            try:
                _, _, head, body = next(records(p.data, at))
            except (ValueError, StopIteration):
                continue
            for key, first in ((self.key, self.seq), (self.later, 0)):
                for seq in range(first, first + tries) if key else ():
                    self.budget.attempt(len(body))
                    if key.open(seq, head, body):
                        if key is self.later:
                            self.later = None
                        self.key, self.seq, self.on = key, seq, True
                        self.buffer.clear()
                        return at
        return None

    def take(self, kind: int, head: bytes, body: bytes, us: int) -> None:
        if not self.on:
            self.on = kind == 20
            return
        if self.v13 and kind != 23 or not self.key:
            return
        got = self.key.open(self.seq, head, body)
        if not got:
            if self.early and not self.count:
                self.skipped += 1
                if self.skipped > PASSED:
                    self.stop = self.fault = "The secret is wrong, or the first record was changed"
                return
            self.seq += 1
            self.bad += 1
            self.fault = self.fault or ("The secret is wrong, or the first record was changed" if not self.count else f"Record {self.count + 1} was changed or damaged")
            self.hole = -1
            if self.bad > 3:
                self.stop = self.fault
            return
        self.seq, self.count, self.bad = self.seq + 1, self.count + 1, 0
        kind, data = got
        if kind == 23 and data:
            self.out.append(Part(us, data, self.hole))
            self.hole = 0
        elif kind == 22 and self.v13:
            self.buffer += data
            for k, _ in messages(self.buffer):
                if k == 20 and self.later is not None:
                    self.key, self.later, self.seq = self.later, None, 0
                elif k == 20 and self.generation == 0 and not self.out:
                    self.key = None  # only the handshake keys are in the log
                elif k == 24:
                    self.generation += 1
                    if self.generation > RENEWED:
                        raise TooMuch
                    self.key, self.seq = self.logged(self.generation) or self.key.next(), 0
        elif kind == 20 and not self.v13:
            self.stop = self.fault = "The two ends agreed on new keys in the middle, which is not supported"


def decrypt(packets, secrets: dict[str, bytes]) -> Opened:
    """Open a connection with the key log's secrets for it."""
    t = talk(packets)
    if not t or t.proto != 6:
        return Opened("other")
    up, down = t.up.pieces(), t.down.pieces()
    try:
        client = first_hello(up[0].data, 1) if up and (up[0].start == 0 or not t.up.opened) else None
    except ValueError:
        client = None
    if not client:
        return Opened("nostart", "The client hello is not stored")
    try:
        server = first_hello(down[0].data, 2) if down and (down[0].start == 0 or not t.down.opened) else None
    except ValueError:
        server = None
    if not server:
        return Opened("gap", "The server's hello is not stored")
    o = Opened("open", "", {0x0304: "TLS 1.3", 0x0303: "TLS 1.2"}.get(server.version, "An older TLS"), suite_name(server.version, server.suite))
    if server.version == 0x0304:
        if server.suite not in SUITES13:
            return Opened("misfit", f"Cipher {o.cipher} is not supported", o.version, o.cipher)

        def key(label: str):
            s = secrets.get(label)
            return Key13(s, server.suite) if s and len(s) == SUITES13[server.suite][3].digest_size else None

        readers, budget = [], Budget()
        for side, early in (("CLIENT", client.early), ("SERVER", False)):
            a, b = key(f"{side}_HANDSHAKE_TRAFFIC_SECRET"), key(f"{side}_TRAFFIC_SECRET_0")
            readers.append(Reader(budget, 0x0304, a, b, early, lambda n, side=side: key(f"{side}_TRAFFIC_SECRET_{n}")))
        have = [bool(key(f"{side}_TRAFFIC_SECRET_0")) for side in ("CLIENT", "SERVER")]
        if not any(have):
            wrong = any(secrets.get(f"{s}_TRAFFIC_SECRET_0") for s in ("CLIENT", "SERVER"))
            return Opened("misfit" if wrong else "missing", "The secrets have the wrong length for its cipher" if wrong else "The key log has only the handshake keys" if any(
                "HANDSHAKE" in k for k in secrets) else "The key log has a TLS 1.2 key, but this is TLS 1.3", o.version, o.cipher)
        if not all(have):
            o.why = f"The key log has only the keys for what the phone {'sent' if have[0] else 'received'}"
    elif server.version == 0x0303:
        have, master = [True, True], secrets.get("CLIENT_RANDOM")
        if not master:
            return Opened("missing", "The key log has TLS 1.3 keys, but this is TLS 1.2", o.version, o.cipher)
        if server.squeezed or not (server.suite in GCM or server.suite in CHACHA or server.suite in CBC):
            return Opened("misfit", "TLS compression is not supported" if server.squeezed else f"Cipher {o.cipher} is not supported", o.version, o.cipher)
        budget = Budget()
        readers = [Reader(budget, 0x0303, Key12(master, server.suite, client.random, server.random, side, server.etm and client.etm)) for side in (True, False)]
    else:
        return Opened("misfit", "Only TLS 1.2 and 1.3 can be decrypted", o.version, o.cipher)
    heavy = False
    for r, pieces in zip(readers, (up, down), strict=True):
        try:
            r.run(pieces)
        except TooMuch:
            heavy = True
    o.up, o.down = readers[0].out, readers[1].out
    used = [r for r, x in zip(readers, have, strict=True) if x]
    lost = sum(r.lost for r in readers) + t.up.tail(up) + t.down.tail(down)
    fault = next((r.fault for r in used if r.fault), "")
    if heavy:
        o.state, o.why = "heavy", ENOUGH
    elif fault:
        o.state, o.why = "misfit", fault
    elif lost:
        o.state, o.why = "gap", f"{lost:,} bytes are missing. What could be read around them is shown."
    elif any(r.skipped and not r.count for r in used):
        o.state, o.why = "misfit", "The secret is wrong, or the first record was changed"
    return o
