"""The envelope phones use, the server's keys, and small helpers.

An envelope is HPKE (X25519, HKDF-SHA256, ChaCha20-Poly1305) around gzipped JSON lines, signed by the phone with
ECDSA P-256. The HPKE info string binds it to one device, one purpose, one id and one time.
"""

import base64
import gzip
import hashlib
import hmac
import os
import zlib

from cryptography.exceptions import InvalidSignature, InvalidTag
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec, x25519
from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305
from cryptography.hazmat.primitives.kdf.hkdf import HKDF
from cryptography.hazmat.primitives.hpke import AEAD, KDF, KEM, Suite

from . import config

SUITE = Suite(KEM.X25519, KDF.HKDF_SHA256, AEAD.CHACHA20_POLY1305)
MAX_PLAIN = 64 * 1024 * 1024
RAW = serialization.Encoding.Raw


class BadEnvelope(Exception):
    pass


def b64(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).decode().rstrip("=")


def unb64(text: str) -> bytes:
    return base64.urlsafe_b64decode(text + "=" * (-len(text) % 4))


# The server's own keys -----------------------------------------------------


def _key_file(name: str) -> bytes:
    """Read a 32-byte key, making it on first use. Two services may race, so the link decides who wins."""
    folder = config.AI_KEYS if name == "ai.key" else config.KEYS
    path = folder / name
    if not path.exists():
        folder.mkdir(parents=True, exist_ok=True, mode=0o700)
        tmp = folder / f".{name}.{os.getpid()}.{os.urandom(4).hex()}"
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "wb") as f:
            f.write(os.urandom(32))
        try:
            os.link(tmp, path)
        except FileExistsError:
            pass
        os.unlink(tmp)
    return path.read_bytes()


def label_key() -> bytes:
    return _key_file("labels.key")


def private_key(name: str) -> x25519.X25519PrivateKey:
    return x25519.X25519PrivateKey.from_private_bytes(_key_file(name))


def public_raw(key: x25519.X25519PrivateKey) -> bytes:
    return key.public_key().public_bytes(RAW, serialization.PublicFormat.Raw)


def box(data: bytes, purpose: bytes | None = None) -> bytes:
    """Encrypt something the server itself has to read later. What was boxed for one purpose doesn't open for another."""
    nonce = os.urandom(12)
    return nonce + ChaCha20Poly1305(_key_file("store.key")).encrypt(nonce, data, purpose)


def unbox(data: bytes, purpose: bytes | None = None) -> bytes:
    return ChaCha20Poly1305(_key_file("store.key")).decrypt(data[:12], data[12:], purpose)


# HPKE ----------------------------------------------------------------------


def seal(data: bytes, public: bytes, info: str) -> bytes:
    return SUITE.encrypt(data, x25519.X25519PublicKey.from_public_bytes(public), info=info.encode())


def unseal(data: bytes, private: x25519.X25519PrivateKey, info: str) -> bytes:
    try:
        return SUITE.decrypt(data, private, info=info.encode())
    except (InvalidTag, ValueError) as e:
        raise BadEnvelope("could not be decrypted") from e


def info(purpose: str, device: str, ident: str, time: int | str) -> str:
    return f"backchatter/1 {purpose} {device} {ident} {time}"


def signed_text(purpose: str, device: str, ident: str, time: int | str, body: bytes) -> bytes:
    return f"{info(purpose, device, ident, time)} {hashlib.sha256(body).hexdigest()}".encode()


def verify(public_spki: bytes, signature: bytes, text: bytes) -> None:
    key = serialization.load_der_public_key(public_spki)
    if not isinstance(key, ec.EllipticCurvePublicKey) or not isinstance(key.curve, ec.SECP256R1):
        raise BadEnvelope("wrong kind of signing key")
    try:
        key.verify(signature, text, ec.ECDSA(hashes.SHA256()))
    except InvalidSignature as e:
        raise BadEnvelope("bad signature") from e


def answer_mac(seal_public: bytes, device: str, text: bytes) -> str:
    """Proves to a phone that this server answered. Over plain HTTP nothing else does."""
    shared = private_key("ingest.key").exchange(x25519.X25519PublicKey.from_public_bytes(seal_public))
    key = HKDF(hashes.SHA256(), 32, salt=None, info=f"backchatter/1 answer {device}".encode()).derive(shared)
    return b64(hmac.digest(key, text, "sha256"))


def gunzip(data: bytes, limit: int = MAX_PLAIN) -> bytes:
    """Unpack, refusing anything that grows past the limit."""
    d = zlib.decompressobj(31)
    try:
        out = d.decompress(data, limit + 1)
    except zlib.error as e:
        raise BadEnvelope("not gzip") from e
    if len(out) > limit or not d.eof:
        raise BadEnvelope("too large once unpacked" if len(out) > limit else "cut short")
    return out


def pack(data: bytes) -> bytes:
    return gzip.compress(data, 6)


def digits(server_key: bytes, code: str, sign_key: bytes, seal_key: bytes) -> str:
    """Six digits both screens show during pairing. A swapped key changes them."""
    h = hashlib.sha256()
    for part in (b"backchatter/1 pair", server_key, code.encode(), sign_key, seal_key):
        h.update(len(part).to_bytes(4, "big") + part)
    return f"{int.from_bytes(h.digest()[:8], 'big') % 1_000_000:06d}"
