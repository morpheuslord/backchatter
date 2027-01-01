"""A phone in Python. It sends exactly what the app sends, and is the reference for PROTOCOL.md."""

import gzip
import hashlib
import json
import os
import time
import uuid

import httpx
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec, x25519
from cryptography.hazmat.primitives.hpke import AEAD, KDF, KEM, Suite

from backchatter.crypto import b64, digits, unb64

SUITE = Suite(KEM.X25519, KDF.HKDF_SHA256, AEAD.CHACHA20_POLY1305)
PART = 8 * 1024 * 1024


def now() -> int:
    return int(time.time() * 1000)


def uuid7(at: int | None = None) -> str:
    b = bytearray((at or now()).to_bytes(6, "big") + os.urandom(10))
    b[6], b[8] = b[6] & 15 | 112, b[8] & 63 | 128
    return str(uuid.UUID(bytes=bytes(b)))


class Phone:
    def __init__(self, url: str, name="Pixel 9", headers=None, kind="phone"):
        self.http = httpx.Client(base_url=url, headers=headers or {}, timeout=60, verify=os.environ.get("BC_CA", True))
        self.name, self.kind = name, kind
        self.sign_key, self.seal_key = ec.generate_private_key(ec.SECP256R1()), x25519.X25519PrivateKey.generate()
        self.device = self.server = self.contents = None

    def pair(self, qr: dict, approves=True) -> str:
        spki = self.sign_key.public_key().public_bytes(serialization.Encoding.DER, serialization.PublicFormat.SubjectPublicKeyInfo)
        raw = self.seal_key.public_key().public_bytes_raw()
        r = self.http.post("/ingest/v1/pair", json={"code": qr["code"], "sign_key": b64(spki), "seal_key": b64(raw), "name": self.name,
                                                    "kind": self.kind, "model": "Pixel 9", "approves": approves})
        r.raise_for_status()
        a = r.json()
        assert a["server_key"] == qr["key"]  # the key from the QR is the one that counts
        self.device, self.server = a["device"], unb64(a["server_key"])
        self.contents = unb64(a["contents_key"])
        mine = digits(self.server, qr["code"], spki, raw)
        assert mine == a["digits"]
        return mine

    def info(self, purpose, ident, when) -> bytes:
        return f"backchatter/1 {purpose} {self.device} {ident} {when}".encode()

    def seal(self, data: bytes, purpose, ident, when, key=None) -> bytes:
        return SUITE.encrypt(data, x25519.X25519PublicKey.from_public_bytes(key or self.server), info=self.info(purpose, ident, when))

    def sign(self, purpose, ident, when, body: bytes) -> str:
        text = self.info(purpose, ident, when) + b" " + hashlib.sha256(body).hexdigest().encode()
        return b64(self.sign_key.sign(text, ec.ECDSA(hashes.SHA256())))

    def headers(self, purpose, ident, when, body=b"") -> dict:
        return {"X-BC-Device": self.device, "X-BC-Id": ident, "X-BC-Time": str(when), "X-BC-Signature": self.sign(purpose, ident, when, body)}

    def batch(self, records: list, purpose="batch", ident=None, when=None) -> tuple[str, int, bytes]:
        ident, when = ident or str(uuid.uuid4()), when or now()
        lines = b"\n".join(json.dumps(r, separators=(",", ":")).encode() for r in records)
        return ident, when, self.seal(gzip.compress(lines), purpose, ident, when)

    def send(self, records: list, **k) -> httpx.Response:
        ident, when, body = self.batch(records, **k)
        return self.http.post("/ingest/v1/batches", content=body, headers=self.headers("batch", ident, when, body))

    def ask(self, purpose: str):
        """GET sessions, tags or approvals, and open the answer."""
        ident, when = str(uuid.uuid4()), now()
        r = self.http.get(f"/ingest/v1/{purpose}", headers=self.headers(purpose, ident, when))
        r.raise_for_status()
        return json.loads(gzip.decompress(SUITE.decrypt(r.content, self.seal_key, info=self.info(f"re:{purpose}", ident, when))))

    def approve(self, ident: str, number) -> httpx.Response:
        body, when = json.dumps({"number": number}).encode(), now()
        rid = str(uuid.uuid4())
        return self.http.post(f"/ingest/v1/approvals/{ident}", content=body, headers=self.headers(f"approve:{ident}", rid, when, body))

    def upload(self, data: bytes, only=None) -> str:
        sha = hashlib.sha256(data).hexdigest()
        parts = max(1, -(-len(data) // PART))
        r = self.http.get(f"/ingest/v1/files/{sha}", headers=self.headers(f"file:{sha}", "x", now())).json()
        for i in r["missing"] if r["known"] else range(parts):
            if only is not None and i not in only:
                continue
            p, when = f"part:{sha}:{i}", now()
            body = self.seal(data[i * PART:(i + 1) * PART], p, "x", when)
            self.last = self.http.put(f"/ingest/v1/files/{sha}/{i}", params={"size": len(data), "parts": parts}, content=body,
                                      headers=self.headers(p, "x", when, body))
            self.last.raise_for_status()
        return sha

    def contents_of(self, record_id: str, at: int, value: dict) -> str:
        import base64
        return base64.b64encode(self.seal(gzip.compress(json.dumps(value).encode()), "contents", record_id, at, self.contents)).decode()


def rec(kind: str, body: dict, at: int | None = None, **more) -> dict:
    at = at or now()
    return {"id": uuid7(at), "kind": kind, "v": 1, "at": at, "body": body, **more}
