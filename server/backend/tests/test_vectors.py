"""vectors/envelope.json lets another implementation check itself byte by byte. Run this file directly to write it again."""

import base64
import gzip
import hashlib
import json
from pathlib import Path

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec, x25519

from . import hpke

FILE = Path(__file__).parents[2] / "vectors" / "envelope.json"


def make() -> dict:
    from backchatter import crypto

    server, seal, eph = (bytes.fromhex(x * 32) for x in ("11", "22", "33"))
    pub = lambda k: x25519.X25519PrivateKey.from_private_bytes(k).public_key().public_bytes_raw()  # noqa: E731
    sign = ec.derive_private_key(int("44" * 32, 16), ec.SECP256R1())
    spki = sign.public_key().public_bytes(serialization.Encoding.DER, serialization.PublicFormat.SubjectPublicKeyInfo)
    device, ident, when, code = "ph_0123456789ab", "0193f0c2-0000-7000-8000-000000000001", 1798781095646, "pairing-code-0001"
    plain = b'{"id":"0193f0c2-0000-7000-8000-000000000002","kind":"flow","v":1,"at":1798781095000,"body":{"app":"com.example.idle","host":"x.tracker.io"}}'
    info = crypto.info("batch", device, ident, when)
    # Stored without compression, so that every gzip library can check its input against these exact bytes.
    packed = gzip.compress(plain, 0, mtime=0)
    s = hpke.seal(packed, pub(server), info.encode(), eph)
    text = crypto.signed_text("batch", device, ident, when, s["envelope"])
    sig = sign.sign(text, ec.ECDSA(hashes.SHA256(), deterministic_signing=True))
    b = crypto.b64
    return {
        "note": "Keys are fixed for checking only. Base64 is urlsafe without padding. Signatures differ on every run on a phone, so check yours with the public key.",
        "keys": {"server_private": b(server), "server_public": b(pub(server)), "ephemeral_private": b(eph), "phone_sign_private_scalar_hex": "44" * 32,
                 "phone_sign_public_spki": b(spki), "phone_seal_private": b(seal), "phone_seal_public": b(pub(seal))},
        "pairing": {"code": code, "digits": crypto.digits(pub(server), code, spki, pub(seal))},
        "batch": {"device": device, "id": ident, "time": when, "info": info, "line": plain.decode(), "gzip": b(packed), "enc": b(s["enc"]),
                  "shared_secret": b(s["shared_secret"]), "key": b(s["key"]), "base_nonce": b(s["base_nonce"]), "envelope": b(s["envelope"]),
                  "body_sha256_hex": hashlib.sha256(s["envelope"]).hexdigest(), "signed_text": text.decode(), "signature": b(sig)},
    }


def test_vectors_are_current_and_the_server_reads_them(env):
    from backchatter import crypto

    v = json.loads(FILE.read_text())
    assert v == make()
    b, k = v["batch"], v["keys"]
    private = x25519.X25519PrivateKey.from_private_bytes(crypto.unb64(k["server_private"]))
    assert crypto.gunzip(crypto.unseal(crypto.unb64(b["envelope"]), private, b["info"])).decode() == b["line"]
    crypto.verify(crypto.unb64(k["phone_sign_public_spki"]), crypto.unb64(b["signature"]), b["signed_text"].encode())
    assert base64.urlsafe_b64decode(b["gzip"] + "==")[:2] == b"\x1f\x8b"


if __name__ == "__main__":
    FILE.write_text(json.dumps(make(), indent=2) + "\n")
