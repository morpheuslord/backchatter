"""Real TLS between two ends in one process, and the key log that goes with it. Runs on its own, because OpenSSL reads the
choice of TLS 1.3 ciphers only once.

    python tls_talk.py '{"cert": "...", "version": "TLSv1_3", "say": [["up", "<hex>"], ["down", "<hex>"]]}'
"""

import json
import os
import ssl
import subprocess
import sys
import tempfile
from functools import lru_cache
from pathlib import Path


@lru_cache
def certificate(kind: str) -> str:
    import datetime

    from cryptography import x509
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import ec, rsa

    key = rsa.generate_private_key(65537, 2048) if kind == "rsa" else ec.generate_private_key(ec.SECP256R1())
    name, t = x509.Name([x509.NameAttribute(x509.NameOID.COMMON_NAME, "a.example")]), datetime.datetime.now(datetime.UTC)
    c = (x509.CertificateBuilder().subject_name(name).issuer_name(name).public_key(key.public_key()).serial_number(1)
         .not_valid_before(t).not_valid_after(t + datetime.timedelta(1)).sign(key, hashes.SHA256()))
    path = Path(tempfile.mkdtemp()) / "cert.pem"
    path.write_bytes(key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()) + c.public_bytes(serialization.Encoding.PEM))
    return str(path)


def talk(say: list[tuple[str, bytes]], version="TLSv1_3", kind="ec", suite13: str | None = None, **more) -> tuple[list[tuple[str, bytes]], str]:
    """What went over the wire, in order, and the key log."""
    env = dict(os.environ)
    with tempfile.NamedTemporaryFile("w", suffix=".cnf") as f:
        if suite13:
            f.write(f"openssl_conf = a\n[a]\nssl_conf = b\n[b]\nsystem_default = c\n[c]\nCiphersuites = {suite13}\n")
            f.flush()
            env["OPENSSL_CONF"] = f.name
        ask = {"cert": certificate(kind), "version": version, "say": [[w, d.hex()] for w, d in say], **more}
        r = json.loads(subprocess.run([sys.executable, __file__], input=json.dumps(ask), env=env, check=True, timeout=60, capture_output=True, text=True).stdout)
    return [(w, bytes.fromhex(d)) for w, d in r["wire"]], r["log"]


def main(a: dict) -> dict:
    with tempfile.TemporaryDirectory() as folder:
        return talk_here(a, os.path.join(folder, "keys.log"))


def talk_here(a: dict, log: str) -> dict:
    ends = {"up": ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT), "down": ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)}
    ends["up"].check_hostname, ends["up"].verify_mode = False, ssl.CERT_NONE
    ends["down"].load_cert_chain(a["cert"])
    ends["up"].keylog_filename = log
    if a.get("curve"):  # the client didn't offer a key for it, so the server asks again
        ends["down"].set_ecdh_curve(a["curve"])
    for c in ends.values():
        c.minimum_version = c.maximum_version = ssl.TLSVersion[a["version"]]
        if a.get("ciphers"):
            c.set_ciphers(a["ciphers"] + ":@SECLEVEL=0")
        if a.get("no_etm"):
            c.options |= 1 << 19
    sent, inbox = {w: ssl.MemoryBIO() for w in ends}, {w: ssl.MemoryBIO() for w in ends}
    client = ends["up"].wrap_bio(inbox["up"], sent["up"], server_hostname="a.example")
    server = ends["down"].wrap_bio(inbox["down"], sent["down"], server_side=True)
    wire, here = [], {"up": client, "down": server}

    def step(w, f):
        try:
            return f()
        except ssl.SSLWantReadError:
            return None
        finally:
            if d := sent[w].read():
                wire.append([w, d.hex()])
                inbox["down" if w == "up" else "up"].write(d)

    done = set()
    while len(done) < 2:
        for w, s in here.items():
            if step(w, lambda s=s: s.do_handshake() or True):
                done.add(w)
    for w, text in a["say"]:
        data, other = bytes.fromhex(text), {"up": "down", "down": "up"}[w]
        step(w, lambda: here[w].write(data))  # noqa: B023
        got = b""
        while len(got) < len(data):
            got += step(other, lambda: here[other].read(1 << 20)) or b""  # noqa: B023
        assert got == data
    return {"wire": wire, "log": Path(log).read_text()}


if __name__ == "__main__":
    print(json.dumps(main(json.load(sys.stdin))))
