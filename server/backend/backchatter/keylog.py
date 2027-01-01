"""Open captured TLS packets with a key log, the same way the Android engine does.

A key log is the SSLKEYLOGFILE format (what Wireshark reads): `LABEL <client_random 64 hex> <secret hex>` lines,
`CLIENT_RANDOM` for the TLS 1.2 master secret and the traffic-secret labels for TLS 1.3. Given a pcap and a log this
parses the log, reassembles each TCP stream, matches a connection by its client random, derives the keys and decrypts
the records. TLS 1.2 and TLS 1.3 over TCP; QUIC is detected and reported as not yet covered.

A pcap and a key log are hostile input: everything is bounded and a malformed one yields a reason, never an exception
that escapes. No secret is ever logged.
"""

from __future__ import annotations

import hashlib
import hmac
import struct

from cryptography.hazmat.primitives.ciphers.aead import AESGCM, ChaCha20Poly1305

MOST_BYTES = 64 << 20
MOST_STREAM = 8 << 20
MOST_RECORDS = 20_000
MOST_PACKETS = 200_000

LABELS = {
    "CLIENT_EARLY_TRAFFIC_SECRET",
    "CLIENT_HANDSHAKE_TRAFFIC_SECRET", "SERVER_HANDSHAKE_TRAFFIC_SECRET",
    "CLIENT_TRAFFIC_SECRET_0", "SERVER_TRAFFIC_SECRET_0",
    "EXPORTER_SECRET", "EARLY_EXPORTER_SECRET",
}

# suite code -> (name, key_len, chacha, hash)
SUITES = {
    0x1301: ("TLS_AES_128_GCM_SHA256", 16, False, "sha256"),
    0x1302: ("TLS_AES_256_GCM_SHA384", 32, False, "sha384"),
    0x1303: ("TLS_CHACHA20_POLY1305_SHA256", 32, True, "sha256"),
    0xC02B: ("ECDHE_ECDSA_AES_128_GCM_SHA256", 16, False, "sha256"),
    0xC02C: ("ECDHE_ECDSA_AES_256_GCM_SHA384", 32, False, "sha384"),
    0xC02F: ("ECDHE_RSA_AES_128_GCM_SHA256", 16, False, "sha256"),
    0xC030: ("ECDHE_RSA_AES_256_GCM_SHA384", 32, False, "sha384"),
    0xCCA8: ("ECDHE_RSA_CHACHA20_POLY1305", 32, True, "sha256"),
    0xCCA9: ("ECDHE_ECDSA_CHACHA20_POLY1305", 32, True, "sha256"),
    0x009C: ("RSA_AES_128_GCM_SHA256", 16, False, "sha256"),
    0x009D: ("RSA_AES_256_GCM_SHA384", 32, False, "sha384"),
}

NO_CLIENT_RANDOM = "The key log has no secret for this connection’s client random"
UNSUPPORTED = "The cipher isn’t one Backchatter can open yet"
QUIC = "This is QUIC, which Backchatter can’t decrypt yet"
NOT_TLS = "This connection isn’t TLS"
NO_HELLO = "The start of the handshake wasn’t captured"
TLS13_KEYS = "The key log is missing this TLS 1.3 session’s traffic secrets"


# ---- key log ----

def parse_keylog(text: str) -> dict[str, dict]:
    """client random (hex) -> {"master": bytes|None, "secrets": {label: bytes}}. Bounded, malformed lines dropped."""
    out: dict[str, dict] = {}
    for raw in text[:MOST_BYTES].splitlines():
        line = raw.strip()
        if not line or line[0] == "#":
            continue
        parts = line.split()
        if len(parts) < 3:
            continue
        label, random, secret_hex = parts[0], parts[1].lower(), parts[2]
        if len(random) != 64 or not _is_hex(random):
            continue
        try:
            secret = bytes.fromhex(secret_hex)
        except ValueError:
            continue
        if not 16 <= len(secret) <= 256:
            continue
        e = out.setdefault(random, {"master": None, "secrets": {}})
        if label == "CLIENT_RANDOM" and len(secret) == 48:
            e["master"] = secret
        elif label in LABELS:
            e["secrets"][label] = secret
    return {r: e for r, e in out.items() if e["master"] or e["secrets"]}


def keylog_summary(text: str) -> dict:
    log = parse_keylog(text)
    return {
        "total": len(log),
        "tls12": sum(1 for e in log.values() if e["master"]),
        "tls13": sum(1 for e in log.values() if e["secrets"]),
    }


def _is_hex(s: str) -> bool:
    return all(c in "0123456789abcdefABCDEF" for c in s)


# ---- TLS key schedule ----

def prf12(secret: bytes, label: bytes, seed: bytes, n: int, h: str) -> bytes:
    ls = label + seed
    out = b""
    a = hmac.new(secret, ls, h).digest()
    while len(out) < n:
        out += hmac.new(secret, a + ls, h).digest()
        a = hmac.new(secret, a, h).digest()
    return out[:n]


def keys12(master: bytes, client_random: bytes, server_random: bytes, key_len: int, h: str):
    block = prf12(master, b"key expansion", server_random + client_random, key_len * 2 + 8, h)
    return block[:key_len], block[key_len:key_len * 2], block[key_len * 2:key_len * 2 + 4], block[key_len * 2 + 4:key_len * 2 + 8]


def hkdf_expand(h: str, prk: bytes, info: bytes, n: int) -> bytes:
    out, t, i = b"", b"", 1
    while len(out) < n:
        t = hmac.new(prk, t + info + bytes([i]), h).digest()
        out += t
        i += 1
    return out[:n]


def expand_label(h: str, secret: bytes, label: str, n: int) -> bytes:
    full = b"tls13 " + label.encode()
    info = struct.pack(">H", n) + bytes([len(full)]) + full + b"\x00"
    return hkdf_expand(h, secret, info, n)


def keys13(secret: bytes, key_len: int, h: str):
    return expand_label(h, secret, "key", key_len), expand_label(h, secret, "iv", 12)


def _nonce(iv: bytes, seq: int) -> bytes:
    s = seq.to_bytes(len(iv), "big")
    return bytes(a ^ b for a, b in zip(iv, s))


def _aead(chacha: bool, key: bytes):
    return ChaCha20Poly1305(key) if chacha else AESGCM(key)


def _open(chacha, key, nonce, aad, ct):
    try:
        return _aead(chacha, key).decrypt(nonce, ct, aad)
    except Exception:
        return None


def open12(chacha, key, fixed_iv, seq, rtype, version, fragment):
    if len(fragment) < 8 + 16:
        return None
    nonce = fixed_iv + fragment[:8]
    plain_len = len(fragment) - 8 - 16
    aad = seq.to_bytes(8, "big") + bytes([rtype, version >> 8, version & 0xFF, plain_len >> 8, plain_len & 0xFF])
    return _open(chacha, key, nonce, aad, fragment[8:])


def open13(chacha, key, iv, seq, rtype, version, fragment):
    if len(fragment) < 16:
        return None
    aad = bytes([rtype, version >> 8, version & 0xFF, len(fragment) >> 8, len(fragment) & 0xFF])
    return _open(chacha, key, _nonce(iv, seq), aad, fragment)


def _inner(plain: bytes):
    end = len(plain) - 1
    while end >= 0 and plain[end] == 0:
        end -= 1
    if end < 0:
        return None
    return plain[end], plain[:end]


# ---- records and handshake ----

def records(stream: bytes):
    out, i = [], 0
    while i + 5 <= len(stream) and len(out) < MOST_RECORDS:
        rtype, ver, ln = stream[i], (stream[i + 1] << 8) | stream[i + 2], (stream[i + 3] << 8) | stream[i + 4]
        if not 20 <= rtype <= 23 or ver >> 8 != 3 or ln > 16640 or i + 5 + ln > len(stream):
            break
        out.append((rtype, ver, stream[i + 5:i + 5 + ln]))
        i += 5 + ln
    return out


def _handshake(recs) -> bytes:
    buf = b""
    for rtype, _, body in recs:
        if rtype != 22:
            break
        if len(buf) < (1 << 20):
            buf += body
    return buf


def _u16(b, o):
    return (b[o] << 8) | b[o + 1]


def _parse_hello(h: bytes, client: bool):
    try:
        p = 4 + 2
        if p + 32 > len(h):
            return None
        random = h[p:p + 32]
        p += 32
        p += 1 + h[p]                                   # session id
        cipher = 0
        if client:
            p += 2 + _u16(h, p)                          # cipher suites
        else:
            cipher = _u16(h, p)
            p += 2
        p += (1 + h[p]) if client else 1                # compression
        tls13, host = False, None
        if p + 2 <= len(h):
            total = _u16(h, p)
            p += 2
            end = min(len(h), p + total)
            while p + 4 <= end:
                ext, ln = _u16(h, p), _u16(h, p + 2)
                p += 4
                if p + ln > end:
                    break
                if ext == 0x002B and not client and ln >= 2 and _u16(h, p) == 0x0304:
                    tls13 = True
                elif ext == 0x0000 and client:
                    host = _sni(h, p, ln)
                p += ln
        return random, cipher, tls13, host
    except Exception:
        return None


def _sni(h, at, ln):
    try:
        if ln < 5:
            return None
        name_len = _u16(h, at + 3)
        if name_len <= 0 or at + 5 + name_len > len(h):
            return None
        return h[at + 5:at + 5 + name_len].decode("ascii", "replace")
    except Exception:
        return None


# ---- reassembly ----

def _assemble(segs):
    if not segs:
        return b""
    seqs = sorted({s[0] for s in segs})
    base, widest = seqs[0], (seqs[0] + (1 << 32)) - seqs[-1]
    for i in range(1, len(seqs)):
        gap = seqs[i] - seqs[i - 1]
        if gap > widest:
            widest, base = gap, seqs[i]
    out, nxt = bytearray(), 0
    for seq, data in sorted(segs, key=lambda s: (s[0] - base) & 0xFFFFFFFF):
        off = (seq - base) & 0xFFFFFFFF
        if off > nxt:
            break
        skip = nxt - off
        if skip >= len(data):
            continue
        out += data[skip:]
        nxt += len(data) - skip
        if len(out) > MOST_STREAM:
            break
    return bytes(out)


def _ip(frame: bytes):
    """(proto, src, sport, dst, dport, seq, payload) from a raw IP packet, or None."""
    if len(frame) < 20:
        return None
    v = frame[0] >> 4
    if v == 4:
        ihl = (frame[0] & 0xF) * 4
        proto, src, dst, l4 = frame[9], frame[12:16], frame[16:20], ihl
    elif v == 6 and len(frame) >= 40:
        proto, src, dst, l4 = frame[6], frame[8:24], frame[24:40], 40
    else:
        return None
    if l4 < 20 or len(frame) < l4 + 4:
        return None
    sport, dport = _u16(frame, l4), _u16(frame, l4 + 2)
    if proto == 6:
        if len(frame) < l4 + 20:
            return None
        seq = int.from_bytes(frame[l4 + 4:l4 + 8], "big")
        off = l4 + ((frame[l4 + 12] >> 4) * 4)
        return 6, src, sport, dst, dport, seq, frame[off:]
    if proto == 17:
        return 17, src, sport, dst, dport, 0, frame[l4 + 8:]
    return None


def read_pcap(data: bytes):
    """Raw-IP (link type 101) packets from a classic pcap. Other link types and pcapng yield an empty list."""
    if len(data) < 24:
        return []
    magic = data[:4]
    if magic in (b"\xa1\xb2\xc3\xd4", b"\xd4\xc3\xb2\xa1"):
        le = magic == b"\xd4\xc3\xb2\xa1"
    else:
        return []
    end = "<" if le else ">"
    link = struct.unpack(end + "I", data[20:24])[0]
    if link != 101:                                      # LINKTYPE_RAW, what Backchatter writes
        return []
    out, i = [], 24
    while i + 16 <= len(data) and len(out) < MOST_PACKETS:
        _, _, incl, _ = struct.unpack(end + "IIII", data[i:i + 16])
        i += 16
        if incl < 0 or i + incl > len(data):
            break
        out.append(data[i:i + incl])
        i += incl
    return out


# ---- the one connection ----

def _result(tls, version, cipher, matched, reason, recs, by, cr, host):
    return {"tls": tls, "version": version, "cipher": cipher, "matched": matched, "reason": reason,
            "records": recs, "bytes": by, "clientRandom": cr, "host": host}


def look(packets: list[bytes], log: dict) -> dict:
    dirs: dict[bytes, list] = {}
    quic = False
    for frame in packets:
        p = _ip(frame)
        if not p:
            continue
        proto, src, sport, dst, dport, seq, payload = p
        if proto == 17:
            if sport == 443 or dport == 443:
                quic = True
            continue
        if not payload:
            continue
        dirs.setdefault((src, sport, dst, dport), []).append((seq, payload))
    if quic:
        return _result(True, None, None, False, QUIC, 0, 0, None, None)
    if not dirs:
        return _result(False, None, None, False, NOT_TLS, 0, 0, None, None)
    streams = [_assemble(v) for v in list(dirs.values())[:2]]
    recs = [records(s) for s in streams]
    hellos = [_hello_of(r, True) for r in recs]
    if hellos[0]:
        ci, si, ch = 0, 1, hellos[0]
    elif len(hellos) > 1 and hellos[1]:
        ci, si, ch = 1, 0, hellos[1]
    else:
        any_recs = any(recs)
        return _result(any_recs, None, None, False, NO_HELLO if any_recs else NOT_TLS, 0, 0, None, None)
    sh = _hello_of(recs[si], False) if si < len(recs) else None
    if not sh:
        return _result(True, None, None, False, NO_HELLO, 0, 0, ch[0].hex(), ch[3])
    suite = SUITES.get(sh[1])
    version = "1.3" if sh[2] else "1.2"
    cr = ch[0].hex()
    if not suite:
        return _result(True, version, "0x%04X" % sh[1], False, UNSUPPORTED, 0, 0, cr, ch[3])
    name, key_len, chacha, h = suite
    entry = log.get(cr)
    if not entry:
        return _result(True, version, name, False, NO_CLIENT_RANDOM, 0, 0, cr, ch[3])
    if sh[2]:
        return _open13(recs[ci], recs[si], key_len, chacha, h, entry, ch, name, cr)
    return _open12(recs[ci], recs[si], ch[0], sh[0], key_len, chacha, h, entry, name, cr, ch[3])


def _hello_of(recs, client):
    h = _handshake(recs)
    if len(h) < 4 or h[0] != (1 if client else 2):
        return None
    return _parse_hello(h, client)


def _open12(client_recs, server_recs, client_random, server_random, key_len, chacha, h, entry, name, cr, host):
    master = entry["master"]
    if not master:
        return _result(True, "1.2", name, False, NO_CLIENT_RANDOM, 0, 0, cr, host)
    ck, sk, ci, si = keys12(master, client_random, server_random, key_len, h)
    recs_n, by = 0, 0
    for recs, key, iv in ((client_recs, ck, ci), (server_recs, sk, si)):
        seq = -1
        for rtype, ver, body in recs:
            if rtype == 20:
                seq = 0
                continue
            if seq < 0:
                continue
            plain = open12(chacha, key, iv, seq, rtype, ver, body)
            seq += 1
            if plain is not None and rtype == 23:
                recs_n += 1
                by += len(plain)
    return _result(True, "1.2", name, recs_n > 0, None if recs_n else "The keys matched but no application data was decrypted", recs_n, by, cr, host)


def _open13(client_recs, server_recs, key_len, chacha, h, entry, ch, name, cr):
    s = entry["secrets"]
    if not s.get("CLIENT_TRAFFIC_SECRET_0") and not s.get("SERVER_TRAFFIC_SECRET_0"):
        return _result(True, "1.3", name, False, TLS13_KEYS, 0, 0, cr, ch[3])
    recs_n, by = 0, 0
    sides = [
        (client_recs, [x for x in (s.get("CLIENT_HANDSHAKE_TRAFFIC_SECRET"), s.get("CLIENT_TRAFFIC_SECRET_0")) if x]),
        (server_recs, [x for x in (s.get("SERVER_HANDSHAKE_TRAFFIC_SECRET"), s.get("SERVER_TRAFFIC_SECRET_0")) if x]),
    ]
    for recs, secrets in sides:
        if not secrets:
            continue
        epochs = [keys13(sec, key_len, h) for sec in secrets]
        epoch, seq = 0, 0
        for rtype, ver, body in recs:
            if rtype != 23:
                continue
            key, iv = epochs[epoch]
            plain = open13(chacha, key, iv, seq, rtype, ver, body)
            if plain is None and epoch + 1 < len(epochs):
                epoch += 1
                seq = 0
                key, iv = epochs[epoch]
                plain = open13(chacha, key, iv, seq, rtype, ver, body)
            seq += 1
            inner = _inner(plain) if plain is not None else None
            if inner and inner[0] == 23:
                recs_n += 1
                by += len(inner[1])
    return _result(True, "1.3", name, recs_n > 0, None if recs_n else "The keys matched but no application data was decrypted", recs_n, by, cr, ch[3])


def decrypt_pcap(pcap_bytes: bytes, keylog_text: str, most_flows: int = 500) -> dict:
    """Group a pcap's packets into connections and open each with the key log. Never raises on bad input."""
    log = parse_keylog(keylog_text)
    packets = read_pcap(pcap_bytes)
    flows: dict[tuple, list[bytes]] = {}
    for frame in packets:
        p = _ip(frame)
        if not p:
            continue
        proto, src, sport, dst, dport, _, _ = p
        key = (proto, *sorted([(src, sport), (dst, dport)]))
        if len(flows) >= most_flows and key not in flows:
            continue
        flows.setdefault(key, []).append(frame)
    conns, matched = [], 0
    for frames in flows.values():
        try:
            r = look(frames, log)
        except Exception:
            r = _result(False, None, None, False, "Couldn’t read this connection", 0, 0, None, None)
        if r["matched"]:
            matched += 1
        conns.append(r)
    conns.sort(key=lambda c: (c["matched"], c["bytes"]), reverse=True)
    return {"connections": conns, "matched": matched, "total": len(conns), "keys": len(log)}
