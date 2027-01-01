"""The web endpoints for the key log: import (encrypted at rest, scoped to the user), state and decrypt.

Needs the real services, so it runs where TEST_DATABASE_URL and TEST_REDIS_URL point at a Postgres and Redis.
"""

from backchatter import keylog

from .test_keylog import C, CR, MASTER, S, client_hello, ipv4_tcp, pcap, record, seal12, server_hello


def _tls12_pcap():
    ck, sk, ci, si = keylog.keys12(MASTER, CR, SR := bytes((100 + i) & 0xFF for i in range(32)), 16, "sha256")
    req, resp = b"GET / HTTP/1.1\r\n\r\n", b"HTTP/1.1 200 OK\r\n\r\nhi"
    cstream = client_hello(0xC02F, False) + record(20, 0x0303, b"\x01") + seal12(ck, ci, 0, 22, 0x0303, b"\x14" * 16) + seal12(ck, ci, 1, 23, 0x0303, req)
    sstream = server_hello(0xC02F, False) + record(20, 0x0303, b"\x01") + seal12(sk, si, 0, 22, 0x0303, b"\x14" * 16) + seal12(sk, si, 1, 23, 0x0303, resp)
    return pcap([ipv4_tcp(C, 44000, S, 443, 1000, cstream), ipv4_tcp(S, 443, C, 44000, 5000, sstream)])


def test_import_state_decrypt_and_clear(owner):
    assert owner.get("/api/keylog").json() == {"total": 0, "tls12": 0, "tls13": 0}

    # Import: only counts come back, never the keys themselves.
    r = owner.post("/api/keylog", json={"text": f"CLIENT_RANDOM {CR.hex()} {MASTER.hex()}\n"})
    assert r.status_code == 200
    assert r.json() == {"total": 1, "tls12": 1, "tls13": 0}
    assert owner.get("/api/keylog").json()["tls12"] == 1

    # Rubbish is rejected.
    assert owner.post("/api/keylog", json={"text": "not a key log"}).status_code == 400

    # Decrypt a captured flow with the stored keys.
    r = owner.post("/api/keylog/decrypt", content=_tls12_pcap(), headers={"Content-Type": "application/octet-stream"})
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["matched"] == 1 and body["total"] == 1
    assert body["connections"][0]["version"] == "1.2"
    assert body["connections"][0]["records"] == 2

    # Clear, then decrypt is refused.
    assert owner.delete("/api/keylog").status_code == 200
    assert owner.get("/api/keylog").json()["total"] == 0
    assert owner.post("/api/keylog/decrypt", content=_tls12_pcap(), headers={"Content-Type": "application/octet-stream"}).status_code == 400
