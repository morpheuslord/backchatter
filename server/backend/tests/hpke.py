"""HPKE base mode written out from RFC 9180 with a chosen ephemeral key. For test vectors only, never for real data."""

import hashlib
import hmac

from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey, X25519PublicKey
from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305

KEM = b"KEM" + (0x0020).to_bytes(2, "big")
SUITE = b"HPKE" + b"".join(x.to_bytes(2, "big") for x in (0x0020, 0x0001, 0x0003))


def extract(salt, label, ikm, suite):
    return hmac.digest(salt or bytes(32), b"HPKE-v1" + suite + label + ikm, hashlib.sha256)


def expand(prk, label, info, n, suite):
    data, out, t, i = n.to_bytes(2, "big") + b"HPKE-v1" + suite + label + info, b"", b"", 1
    while len(out) < n:
        t = hmac.digest(prk, t + data + bytes([i]), hashlib.sha256)
        out, i = out + t, i + 1
    return out[:n]


def seal(plain: bytes, to: bytes, info: bytes, ephemeral: bytes) -> dict:
    e = X25519PrivateKey.from_private_bytes(ephemeral)
    enc = e.public_key().public_bytes_raw()
    dh = e.exchange(X25519PublicKey.from_public_bytes(to))
    shared = expand(extract(b"", b"eae_prk", dh, KEM), b"shared_secret", enc + to, 32, KEM)
    context = b"\0" + extract(b"", b"psk_id_hash", b"", SUITE) + extract(b"", b"info_hash", info, SUITE)
    secret = extract(shared, b"secret", b"", SUITE)
    key, nonce = expand(secret, b"key", context, 32, SUITE), expand(secret, b"base_nonce", context, 12, SUITE)
    return {"enc": enc, "shared_secret": shared, "key": key, "base_nonce": nonce, "envelope": enc + ChaCha20Poly1305(key).encrypt(nonce, plain, b"")}
