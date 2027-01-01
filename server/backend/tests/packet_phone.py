"""The packet stream as the app sends it, and made-up packets to send. Reference for the part "Whole packets" of PROTOCOL.md."""

import gzip
import hashlib
import hmac
import ipaddress
import json
import struct
import time
import uuid

import websockets.sync.client as ws
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import x25519
from cryptography.hazmat.primitives.kdf.hkdf import HKDF

from backchatter.crypto import b64

from .phone import Phone, now

PHONE = "10.111.0.2"


def us() -> int:
    return time.time_ns() // 1000


def contents(run: str, seq: int, packets: list, flows=(), lost=0, **more) -> bytes:
    """`packets` holds (flow, time, bytes) or (flow, time, bytes, real length)."""
    line = json.dumps({"run": run, "seq": seq, "lost": lost, "flows": list(flows), **more}, separators=(",", ":")).encode()
    return line + b"\n" + b"".join(struct.pack("<IQII", p[0], p[1], p[3] if len(p) > 3 else len(p[2]), len(p[2])) + p[2] for p in packets)


def frame(phone: Phone, plain: bytes) -> tuple[str, int, bytes]:
    ident, when = str(uuid.uuid4()), now()
    body = phone.seal(gzip.compress(plain, 1), "packets", ident, when)
    head = json.dumps({"id": ident, "time": when, "sig": phone.sign("packets", ident, when, body)}).encode()
    return ident, when, len(head).to_bytes(2, "big") + head + body


def proof(phone: Phone, purpose, ident, when, status, body: bytes) -> str:
    shared = phone.seal_key.exchange(x25519.X25519PublicKey.from_public_bytes(phone.server))
    key = HKDF(hashes.SHA256(), 32, None, f"backchatter/1 answer {phone.device}".encode()).derive(shared)
    return b64(hmac.digest(key, f"backchatter/1 answer {purpose} {phone.device} {ident} {when} {status} {hashlib.sha256(body).hexdigest()}".encode(), "sha256"))


class Stream:
    def __init__(self, phone: Phone, url: str | None = None, headers=None, ssl=None):
        self.phone, self.sent = phone, {}
        url = (url or str(phone.http.base_url)).replace("http", "ws", 1).rstrip("/") + "/ingest/v1/packets"
        self.opened = ws.connect(url, additional_headers={**(headers or {}), **phone.headers("packets", str(uuid.uuid4()), now()), "X-BC-Mac": "1"}, ssl=ssl, compression=None)
        self.ws = self.opened.__enter__()

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.opened.__exit__(None, None, None)

    def push(self, plain: bytes) -> None:
        ident, when, data = frame(self.phone, plain)
        self.sent[ident] = when
        self.ws.send(data)

    def answer(self) -> dict:
        mac, _, text = self.ws.recv(60).partition(".")
        a = json.loads(text)
        assert hmac.compare_digest(mac, proof(self.phone, "packets", a["id"], self.sent.pop(a["id"]), 200, text.encode()))
        return a

    def send(self, *a, **k) -> dict:
        self.push(contents(*a, **k))
        return self.answer()


def reached(phone: Phone, run: str) -> int:
    ident, when, purpose = str(uuid.uuid4()), now(), f"packets:{run}"
    r = phone.http.get(f"/ingest/v1/{purpose.replace(':', '/')}", headers=phone.headers(purpose, ident, when))
    assert r.status_code == 200 and r.headers["x-bc-answer"] == proof(phone, purpose, ident, when, 200, r.content), r.text
    return r.json()["have"]


# Packets ---------------------------------------------------------------------------------


def total(data: bytes) -> int:
    data += b"\0" * (len(data) % 2)
    n = sum(struct.unpack(f">{len(data) // 2}H", data))
    while n >> 16:
        n = (n & 0xFFFF) + (n >> 16)
    return ~n & 0xFFFF


def ip(src: str, dst: str, proto: int, data: bytes) -> bytes:
    a, b = ipaddress.ip_address(src), ipaddress.ip_address(dst)
    at = 16 if proto == 6 else 6
    fake = a.packed + b.packed + struct.pack(">II", len(data), proto)
    data = data[:at] + struct.pack(">H", total(fake + data)) + data[at + 2:]
    if a.version == 6:
        return struct.pack(">IHBB", 6 << 28, len(data), proto, 64) + a.packed + b.packed + data
    head = struct.pack(">BBHHHBBH", 0x45, 0, 20 + len(data), 1, 0x4000, 64, proto, 0) + a.packed + b.packed
    return head[:10] + struct.pack(">H", total(head)) + head[12:] + data


def tcp(src, sport, dst, dport, flags, data=b"", seq=0, ack=0) -> bytes:
    bits = sum(1 << "FSRPA".index(x) for x in flags)
    extra = bytes.fromhex("020405b40402080a000000010000000001030307") if "S" in flags else b""
    return ip(src, dst, 6, struct.pack(">HHIIBBHHH", sport, dport, seq, ack, (20 + len(extra)) // 4 << 4, bits, 65535, 0, 0) + extra + data)


def udp(src, sport, dst, dport, data=b"") -> bytes:
    return ip(src, dst, 17, struct.pack(">HHHH", sport, dport, 8 + len(data), 0) + data)


def record(kind: int, data: bytes) -> bytes:
    return bytes([kind, 3, 3]) + len(data).to_bytes(2, "big") + data


def hello(kind: int, host: str = "") -> bytes:
    name = host.encode()
    ext = struct.pack(">HHHBH", 0, len(name) + 5, len(name) + 3, 0, len(name)) + name if name else b""
    body = b"\3\3" + bytes(32) + (b"\0\0\2\x13\1\1\0" if kind == 1 else b"\0\x13\1\0") + len(ext).to_bytes(2, "big") + ext
    return record(22, bytes([kind]) + len(body).to_bytes(3, "big") + body)


def question(host: str) -> bytes:
    return bytes.fromhex("1234 0100 0001 0000 0000 0000") + b"".join(bytes([len(x)]) + x.encode() for x in host.split(".")) + bytes.fromhex("00 0001 0001")
