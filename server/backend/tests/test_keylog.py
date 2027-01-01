"""The key-log parser and TLS decryptor on their own: known PRF/HKDF vectors and an end-to-end pcap decrypt.

These need no database, so they run with a plain `pytest tests/test_keylog.py`.
"""

import struct

from cryptography.hazmat.primitives.ciphers.aead import AESGCM

from backchatter import keylog

CR = bytes(range(1, 33))
SR = bytes((100 + i) & 0xFF for i in range(32))
MASTER = bytes((i * 7 + 3) & 0xFF for i in range(48))


# ---- building captured flows ----

def record(rtype, ver, body):
    return bytes([rtype, ver >> 8, ver & 0xFF, len(body) >> 8, len(body) & 0xFF]) + body


def client_hello(cipher, tls13):
    b = b"\x03\x03" + CR + b"\x00" + struct.pack(">H", 2) + struct.pack(">H", cipher) + b"\x01\x00"
    ext = b"\x00\x2b\x00\x03\x02\x03\x04" if tls13 else b""
    b += struct.pack(">H", len(ext)) + ext
    return record(22, 0x0301, b"\x01" + struct.pack(">I", len(b))[1:] + b)


def server_hello(cipher, tls13):
    b = b"\x03\x03" + SR + b"\x00" + struct.pack(">H", cipher) + b"\x00"
    ext = b"\x00\x2b\x00\x02\x03\x04" if tls13 else b""
    b += struct.pack(">H", len(ext)) + ext
    return record(22, 0x0303, b"\x02" + struct.pack(">I", len(b))[1:] + b)


def seal12(key, fixed_iv, seq, rtype, version, plain):
    explicit = seq.to_bytes(8, "big")
    aad = seq.to_bytes(8, "big") + bytes([rtype, version >> 8, version & 0xFF, len(plain) >> 8, len(plain) & 0xFF])
    ct = AESGCM(key).encrypt(fixed_iv + explicit, plain, aad)
    return record(rtype, version, explicit + ct)


def seal13(key, iv, seq, inner, content):
    plain = content + bytes([inner])
    aad = bytes([23, 3, 3, (len(plain) + 16) >> 8, (len(plain) + 16) & 0xFF])
    ct = AESGCM(key).encrypt(keylog._nonce(iv, seq), plain, aad)
    return record(23, 0x0303, ct)


def ipv4_tcp(src, sport, dst, dport, seq, payload):
    ip = bytes([0x45, 0, 0, 0, 0, 0, 0, 0, 64, 6, 0, 0]) + bytes(src) + bytes(dst)
    tcp = struct.pack(">HHIIBBHHH", sport, dport, seq, 1, 0x50, 0x18, 65535, 0, 0)
    pkt = ip + tcp + payload
    return pkt[:2] + struct.pack(">H", len(pkt)) + pkt[4:]


def pcap(frames):
    out = struct.pack("<IHHiIII", 0xA1B2C3D4, 2, 4, 0, 0, 65535, 101)
    for i, f in enumerate(frames):
        out += struct.pack("<IIII", 1_798_000_000 + i, 0, len(f), len(f)) + f
    return out


C = [10, 0, 0, 2]
S = [203, 0, 113, 9]


# ---- parser ----

def test_parse_master_and_tls13():
    cr = "a" * 64
    log = keylog.parse_keylog(f"CLIENT_RANDOM {cr} {'b' * 96}\nSERVER_TRAFFIC_SECRET_0 {cr} {'c' * 64}\n")
    assert log[cr]["master"] == bytes.fromhex("b" * 96)
    assert log[cr]["secrets"]["SERVER_TRAFFIC_SECRET_0"] == bytes.fromhex("c" * 64)
    assert keylog.keylog_summary(f"CLIENT_RANDOM {cr} {'b' * 96}") == {"total": 1, "tls12": 1, "tls13": 0}


def test_parse_drops_malformed():
    cr = "a" * 64
    text = f"# c\nRSA 0123 deadbeef\nCLIENT_RANDOM short {'b' * 96}\nCLIENT_RANDOM {cr} zz\ngarbage\n"
    assert keylog.parse_keylog(text) == {}


def test_prf12_known_vector():
    secret = bytes.fromhex("9bbe436ba940f017b17652849a71db35")
    seed = bytes.fromhex("a0ba9f936cda311827a6f796ffd5198c")
    want = bytes.fromhex(
        "e3f229ba727be17b8d122620557cd453c2aab21d07c3d495329b52d4e61edb5a6b301791e90d35c9c9a46b4e14baf9af0fa022f7077def17abfd3797c0564bab4fbc91666e9def9b97fce34f796789baa48082d122ee42c5a72e5a5110fff70187347b66")
    assert keylog.prf12(secret, b"test label", seed, 100, "sha256") == want


def test_expand_label_rfc8448():
    secret = bytes.fromhex("b67b7d690cc16c4e75e54213cb2d37b4e9c912bcded9105d42befd59d391ad38")
    key, iv = keylog.keys13(secret, 16, "sha256")
    assert key == bytes.fromhex("3fce516009c21727d0f2e4e86ee403bc")
    assert iv == bytes.fromhex("5d313eb2671276ee13000b30")


# ---- end to end ----

def test_decrypt_tls12_pcap():
    key_len, h = 16, "sha256"
    ck, sk, ci, si = keylog.keys12(MASTER, CR, SR, key_len, h)
    req, resp = b"GET / HTTP/1.1\r\n\r\n", b"HTTP/1.1 200 OK\r\n\r\nhi"
    cstream = client_hello(0xC02F, False) + record(20, 0x0303, b"\x01") + seal12(ck, ci, 0, 22, 0x0303, b"\x14" * 16) + seal12(ck, ci, 1, 23, 0x0303, req)
    sstream = server_hello(0xC02F, False) + record(20, 0x0303, b"\x01") + seal12(sk, si, 0, 22, 0x0303, b"\x14" * 16) + seal12(sk, si, 1, 23, 0x0303, resp)
    data = pcap([ipv4_tcp(C, 44000, S, 443, 1000, cstream), ipv4_tcp(S, 443, C, 44000, 5000, sstream)])
    r = keylog.decrypt_pcap(data, f"CLIENT_RANDOM {CR.hex()} {MASTER.hex()}\n")
    assert r["matched"] == 1 and r["total"] == 1
    c = r["connections"][0]
    assert c["version"] == "1.2" and c["cipher"] == "ECDHE_RSA_AES_128_GCM_SHA256"
    assert c["records"] == 2 and c["bytes"] == len(req) + len(resp)


def test_decrypt_tls13_pcap():
    key_len, h = 16, "sha256"
    chs, shs, cts, sts = bytes([0x11]) * 32, bytes([0x22]) * 32, bytes([0x33]) * 32, bytes([0x44]) * 32
    ckh, cka = keylog.keys13(chs, key_len, h), keylog.keys13(cts, key_len, h)
    skh, ska = keylog.keys13(shs, key_len, h), keylog.keys13(sts, key_len, h)
    resp = b"HTTP/1.1 200 OK"
    cstream = client_hello(0x1301, True) + record(20, 0x0303, b"\x01") + seal13(*ckh, 0, 22, b"\x14" * 20) + seal13(*cka, 0, 23, b"GET /")
    sstream = (server_hello(0x1301, True) + record(20, 0x0303, b"\x01")
               + seal13(*skh, 0, 22, b"\x0b" * 30) + seal13(*skh, 1, 22, b"\x14" * 20) + seal13(*ska, 0, 23, resp))
    data = pcap([ipv4_tcp(C, 44000, S, 443, 1000, cstream), ipv4_tcp(S, 443, C, 44000, 5000, sstream)])
    text = "".join(f"{lbl} {CR.hex()} {sec.hex()}\n" for lbl, sec in [
        ("CLIENT_HANDSHAKE_TRAFFIC_SECRET", chs), ("SERVER_HANDSHAKE_TRAFFIC_SECRET", shs),
        ("CLIENT_TRAFFIC_SECRET_0", cts), ("SERVER_TRAFFIC_SECRET_0", sts)])
    r = keylog.decrypt_pcap(data, text)
    c = r["connections"][0]
    assert c["matched"] and c["version"] == "1.3"
    assert c["records"] == 2 and c["bytes"] == len(b"GET /") + len(resp)


def test_unmatched_reasons():
    data = pcap([ipv4_tcp(C, 44000, S, 443, 1000, client_hello(0xC02F, False)), ipv4_tcp(S, 443, C, 44000, 5000, server_hello(0xC02F, False))])
    r = keylog.decrypt_pcap(data, "")
    assert r["connections"][0]["reason"] == keylog.NO_CLIENT_RANDOM

    bad = pcap([ipv4_tcp(C, 44000, S, 443, 1000, client_hello(0x0005, False)), ipv4_tcp(S, 443, C, 44000, 5000, server_hello(0x0005, False))])
    assert keylog.decrypt_pcap(bad, "")["connections"][0]["reason"] == keylog.UNSUPPORTED
