"""Key logs: real TLS made by Python's ssl module, cut into packets here, and opened again."""

import gzip
import json
import os
import shutil
import struct
import subprocess
import uuid

import httpx
import pytest
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.hkdf import HKDFExpand
from hpack import Encoder

from backchatter import packet_store, plain, tls

from .conftest import LAB, ORIGIN, inside
from .packet_phone import PHONE, Stream, contents, tcp, udp, us
from .phone import rec
from .test_packets import NET, flow, rows
from .tls_talk import talk

BIG = bytes(range(256)) * 200
ASK = b"GET /v1/me?x=1 HTTP/1.1\r\nHost: a.example\r\nCookie: sid=abc\r\n\r\n"
ANSWER = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\nContent-Encoding: gzip\r\n\r\n"
SAY = [("up", ASK), ("down", ANSWER + b"".join(b"%x\r\n%s\r\n" % (len(x), x) for x in (gzip.compress(b"hello there " * 50)[i:i + 40] for i in range(0, 80, 40)) if x) + b"0\r\n\r\n"),
       ("up", b"POST /up HTTP/1.1\r\nHost: a.example\r\nContent-Length: %d\r\n\r\n" % len(BIG) + BIG), ("down", b"HTTP/1.1 204 No Content\r\n\r\n")]


def cut(wire, sport=40000, mss=1300, t=None, syn=True) -> list[tuple[int, bytes]]:
    """TCP packets for what each end sent, as (time, packet)."""
    t, at, out = t or us(), {"up": 2**32 - 2000, "down": 7000}, []  # the numbers run over on the way
    ends = {"up": (PHONE, sport, NET, 443), "down": (NET, 443, PHONE, sport)}
    def put(w, flags, data=b""):
        nonlocal t
        t += 100
        out.append((t, tcp(*ends[w], flags, data, seq=at[w], ack=at["down" if w == "up" else "up"] if "A" in flags else 0)))
        at[w] = (at[w] + len(data) + ("S" in flags or "F" in flags)) % 2**32
    if syn:
        put("up", "S"), put("down", "SA"), put("up", "A")
    for w, data in wire:
        for i in range(0, len(data), mss):
            put(w, "PA", data[i:i + mss])
    put("up", "FA"), put("down", "FA"), put("up", "A")
    return out


def secrets(log: str) -> dict:
    return {label: s for (_, label), s in packet_store.read_log(log.splitlines())[0].items()}


def run(packets, log) -> tls.Opened:
    return tls.decrypt([(t, len(p), p) for t, p in packets], secrets(log))


def said(parts) -> bytes:
    return b"".join(p.data for p in parts)


UP, DOWN = (b"".join(d for w, d in SAY if w == side) for side in ("up", "down"))

KINDS = {
    "1.3 default": {}, "1.3 asked again": {"curve": "secp384r1"},
    "1.3 AES-128": {"suite13": "TLS_AES_128_GCM_SHA256"}, "1.3 ChaCha": {"suite13": "TLS_CHACHA20_POLY1305_SHA256"},
    **{f"1.2 {c}{' no etm' if x else ''}": {"version": "TLSv1_2", "ciphers": c, "kind": "rsa", "no_etm": x} for c, x in (
        ("ECDHE-RSA-AES128-GCM-SHA256", False), ("ECDHE-RSA-AES256-GCM-SHA384", False), ("ECDHE-RSA-CHACHA20-POLY1305", False), ("AES128-GCM-SHA256", False),
        ("AES128-SHA", False), ("AES128-SHA", True), ("AES256-SHA256", True), ("ECDHE-RSA-AES256-SHA384", False), ("ECDHE-RSA-AES256-SHA384", True), ("ECDHE-RSA-AES128-SHA256", False))},
}


@pytest.mark.parametrize("kind", KINDS)
def test_every_cipher(kind):
    wire, log = talk(SAY, **KINDS[kind])
    packets = cut(wire)
    o = run(packets, log)
    assert (o.state, o.why) == ("open", "") and o.version == f"TLS {kind[:3]}", o.why
    assert said(o.up) == UP and said(o.down) == DOWN
    # Out of order, and some twice
    shuffled = [p for i in range(0, len(packets), 3) for p in packets[i:i + 3][::-1]]
    shuffled = shuffled[:5] + shuffled[2:9] + shuffled[5:]
    o = run(shuffled, log)
    assert o.state == "open" and said(o.up) == UP and said(o.down) == DOWN
    # A packet missing in the large upload: what comes before and after is still read
    i = next(i for i, (_, p) in enumerate(packets) if len(p) == 1340 and i > len(packets) // 2)
    o = run(packets[:i] + packets[i + 1:], log)
    assert o.state == "gap" and "1,300 bytes" in o.why and said(o.down) == DOWN
    assert len(UP) * .5 < len(said(o.up)) < len(UP) and said(o.up).startswith(ASK) and said(o.up).endswith(BIG[-500:]) and sum(p.lost != 0 for p in o.up) == 1
    # Another connection's secrets, and a changed byte
    wrong = {k: bytes(len(v)) for k, v in secrets(log).items()}
    o = tls.decrypt([(t, len(p), p) for t, p in packets], wrong)
    assert o.state == "misfit" and "wrong" in o.why and not o.up
    t, p = packets[i]
    o = run(packets[:i] + [(t, p[:-5] + bytes([p[-5] ^ 1]) + p[-4:])] + packets[i + 1:], log)
    assert o.state == "misfit" and "changed or damaged" in o.why and said(o.up).startswith(ASK)


def test_half_a_log_and_no_log():
    wire, log = talk(SAY)
    packets = cut(wire)
    only = lambda *words: run(packets, "\n".join(x for x in log.splitlines() if any(x.startswith(w) for w in words)))  # noqa: E731
    o = only("SERVER")
    assert o.state == "open" and "received" in o.why and said(o.down) == DOWN and not o.up
    o = only("CLIENT_TRAFFIC", "SERVER_TRAFFIC")  # without the handshake's keys it still opens
    assert o.state == "open" and said(o.up) == UP and said(o.down) == DOWN
    assert only("CLIENT_HAND", "SERVER_HAND").state == "missing"
    o = tls.decrypt([(t, len(p), p) for t, p in packets], {"CLIENT_RANDOM": bytes(48)})
    assert o.state == "missing" and "TLS 1.3" in o.why


def test_new_keys_in_the_middle():
    wire, log = talk([("up", b"before")], suite13="TLS_AES_128_GCM_SHA256")
    secret = secrets(log)["CLIENT_TRAFFIC_SECRET_0"]
    grow = lambda s, label, n: HKDFExpand(hashes.SHA256(), n, struct.pack(">HB", n, 6 + len(label)) + b"tls13 " + label + b"\0").derive(s)  # noqa: E731

    def record(s, seq, kind, data):
        head = b"\x17\3\3" + struct.pack(">H", len(data) + 17)
        nonce = (int.from_bytes(grow(s, b"iv", 12), "big") ^ seq).to_bytes(12, "big")
        return head + AESGCM(grow(s, b"key", 16)).encrypt(nonce, data + bytes([kind]), head)

    later = grow(secret, b"traffic upd", 32)
    wire += [("up", record(secret, 1, 22, b"\x18\0\0\1\0")), ("up", record(later, 0, 23, b" after")), ("up", record(later, 1, 23, b" more"))]
    assert said(run(cut(wire), log).up) == b"before after more"


def frame(kind, flags, stream, data=b"") -> bytes:
    return len(data).to_bytes(3, "big") + bytes([kind, flags]) + stream.to_bytes(4, "big") + data


def h2() -> list[tuple[str, bytes]]:
    a, z = Encoder(), Encoder()
    ask = lambda path, method="GET": a.encode([(":method", method), (":scheme", "https"), (":authority", "a.example"), (":path", path), ("x-token", "abc")])  # noqa: E731
    first = ask("/one")
    return [("up", plain.PREFACE + frame(4, 0, 0) + frame(1, 1, 1, first[:5]) + frame(9, 4, 1, first[5:]) + frame(1, 4 | 8, 3, b"\2" + ask("/two", "POST") + b"\0\0") + frame(0, 1, 3, b'{"a":1}')),
            ("down", frame(4, 0, 0) + frame(1, 4, 3, z.encode([(":status", "201")])) + frame(1, 4, 1, z.encode([(":status", "200"), ("content-type", "text/plain")])) + frame(0, 0, 1, b"first ")
             + frame(0, 1, 3, b"") + frame(0, 0, 1, b"answer") + frame(1, 5, 1, z.encode([("x-end", "yes")])))]


def test_http():
    wire, log = talk(SAY)
    o = run(cut(wire), log)
    r = plain.read(o.up, o.down)
    assert r["protocol"] == "HTTP/1.1" and [(x["method"], x["url"], x["status"]) for x in r["requests"]] == [("GET", "a.example/v1/me?x=1", 200), ("POST", "a.example/up", 204)]
    assert plain.show(r["requests"][0]["res"]["body"], "gzip")["text"].startswith("hello there") and r["requests"][1]["req"]["body"] == BIG and not r["turns"]
    wire, log = talk(h2())
    o = run(cut(wire), log)
    r = plain.read(o.up, o.down)
    one, two = r["requests"]
    assert r["protocol"] == "HTTP/2" and (one["url"], one["status"], one["res"]["body"], one["res"]["cut"]) == ("a.example/one", 200, b"first answer", False)
    assert ["x-end", "yes"] in one["res"]["headers"] and (two["method"], two["status"], two["req"]["body"]) == ("POST", 201, b'{"a":1}') and not two["res"]["cut"] and not one["req"]["cut"]
    # Anything cut or broken still gives an answer, and a small body can't unpack into a huge one
    up, down = said(o.up), said(o.down)
    for a, z in ((up, down), (UP[:900], DOWN)):
        for i in range(0, len(a), 7):
            plain.read([tls.Part(1, a[:i])], [tls.Part(1, z[:i])])
            plain.read([tls.Part(1, a[:i] + os.urandom(9) + a[i:])], [tls.Part(1, z[:i] + os.urandom(9) + z[i:])])
    assert plain.show(gzip.compress(bytes(50_000_000)), "gzip")["unpacked"] <= plain.UNPACKED


def test_what_counts_as_a_line():
    good = f"CLIENT_RANDOM {'ab' * 32} {'cd' * 48}"
    found, used, other = packet_store.read_log(["# made by x", "", good, good.replace(" ", "\t"), f"CLIENT_RANDOM {'ab' * 32} {'cd' * 32}", f"EXPORTER_SECRET {'ab' * 32} {'cd' * 48}", "junk",
                                                f"SERVER_TRAFFIC_SECRET_3 {'AB' * 32} {'cd' * 32}", 5])
    assert (len(found), used, other) == (2, 3, 4)


# Through the server -------------------------------------------------------------------------


def give(owner, text, **headers) -> httpx.Response:
    return owner.post("/api/packets/keys", content=text, headers={"Content-Type": "text/plain", **headers})


def opened(owner, f, **params) -> dict:
    r = owner.get(f"/api/packets/flows/{f['id']}/plain", params=params)
    assert r.status_code == 200, r.text
    return r.json()


def test_each_state(owner, phone):
    t = us() - 300_000_000  # nothing more is expected of them
    made = {k: talk(SAY) for k in ("open", "missing", "gap", "misfit", "nostart")}
    old = talk(SAY, version="TLSv1_2", ciphers="ECDHE-ECDSA-AES128-GCM-SHA256")
    packets = {k: cut(w, 40_000 + i, t=t) for i, (k, (w, _)) in enumerate(made.items())}
    packets["old"] = cut(old[0], 41_000, t=t)
    del packets["gap"][20]
    packets["nostart"] = packets["nostart"][12:]
    packets["quic"] = [(t, udp(PHONE, 5000, NET, 443, b"\xc3\0\0\0\1" + bytes(1200)))]
    packets["other"] = [(t + i, tcp(PHONE, 5001, NET, 80, f, d, seq=q)) for i, (f, d, q) in enumerate((("S", b"", 0), ("PA", b"GET /clear HTTP/1.1\r\nHost: a.example\r\n\r\n", 1)))]
    flows = {k: flow(i, None) for i, k in enumerate(packets, 1)}
    with Stream(phone, headers=LAB) as s:
        run_ = str(uuid.uuid4())
        for seq, half in enumerate((lambda x: x[:len(x) // 2], lambda x: x[len(x) // 2:]), 1):  # each connection lies in two chunks
            s.send(run_, seq, [(flows[k]["n"], *p) for k, v in packets.items() for p in half(v)], flows=list(flows.values()) if seq == 1 else [])
    bad = made["misfit"][1].split("\n")
    bad = "\n".join(x[:-6] + "abcdef" if "TRAFFIC" in x else x for x in bad)
    log = "\n".join(["# a comment", "what is this", made["open"][1], made["gap"][1], made["nostart"][1], bad, old[1], f"CLIENT_RANDOM {'12' * 32} {'ab' * 48}"])
    r = give(owner, log)
    assert r.status_code == 200, r.text
    r = r.json()
    assert (r["lines"], r["sessions"], r["waiting"], r["matched"], r["opened"], r["later"]) == (18, 6, 2, 4, 2, 0), r
    assert {x["id"]: x["state"] for x in r["failed"]} == {flows["gap"]["id"]: "gap", flows["misfit"]["id"]: "misfit"}
    listed = {x["id"]: x for x in owner.get("/api/packets/states").json()["connections"]}
    want = {k: k for k in flows} | {"old": "open"}
    assert {k: listed[f["id"]]["state"] for k, f in flows.items()} == want
    assert listed[flows["open"]["id"]]["host"] == "a.example"  # the name it asked for
    assert all(r["states"].get(x) for x in ("open", "missing", "gap", "misfit", "nostart", "quic", "other"))
    assert {k: owner.get(f"/api/packets/flows/{f['id']}/state").json()["state"] for k, f in flows.items()} == want

    x = opened(owner, flows["open"])
    assert (x["state"], x["version"], x["protocol"], x["whole"], x["more"]) == ("open", "TLS 1.3", "HTTP/1.1", True, False)
    assert [q["url"] for q in x["requests"]] == ["a.example/v1/me?x=1", "a.example/up"]
    one = opened(owner, flows["open"], one=0)
    assert one["res"]["body"]["text"].startswith("hello there") and ["Cookie", "sid=abc"] in one["req"]["headers"]
    assert opened(owner, flows["old"])["cipher"] == "AES-128-GCM" and opened(owner, flows["other"])["requests"][0]["url"] == "a.example/clear"
    x = opened(owner, flows["missing"])
    assert x["state"] == "missing" and not x["requests"] and not x["turns"]
    assert opened(owner, flows["gap"])["requests"][0]["status"] == 200

    # The right secret later replaces the wrong one
    assert give(owner, made["misfit"][1]).json()["opened"] == 1
    # Another tester's log for a connection that isn't here opens nothing, and junk is refused
    assert give(owner, "hello").status_code == 400 and give(owner, b"\0" * (5 * 1024 * 1024 + 1)).status_code == 413

    # Secrets lie encrypted, and nowhere else
    secret = secrets(old[1])["CLIENT_RANDOM"]
    kept = rows("SELECT * FROM packet_keys WHERE label='CLIENT_RANDOM'")
    assert kept and not any(secret in bytes(k["secret"]) for k in kept)
    whole = json.dumps(rows("SELECT * FROM audit") + rows("SELECT * FROM settings") + rows("SELECT * FROM jobs"), default=str)
    assert secret.hex() not in whole and "Imported a key log" in whole
    assert not any("sid=abc" in json.dumps(y) for y in (owner.get("/api/search", params={"q": "sid=abc"}).json(), rows("SELECT words FROM records")))

    # For Wireshark
    f = flows["open"]
    text = owner.get(f"/api/packets/flows/{f['id']}/keylog").text
    assert set(text.splitlines()) == {y for y in made["open"][1].splitlines() if "TRAFFIC" in y}
    assert owner.get(f"/api/packets/flows/{flows['missing']['id']}/keylog").status_code == 404
    r = owner.get("/api/packets/pcap", params={"record": f["id"]})
    assert r.headers["content-disposition"].endswith('.pcapng"') and struct.unpack_from("<I", r.content) == (0x0A0D0D0A,)
    at, kinds = 0, []
    while at < len(r.content):
        kind, size = struct.unpack_from("<II", r.content, at)
        assert size % 4 == 0 and struct.unpack_from("<I", r.content, at + size - 4) == (size,)
        kinds.append(kind)
        at += size
    assert kinds == [0x0A0D0D0A, 1, 10] + [6] * len(packets["open"]) and text.encode() in r.content
    plain_ = owner.get("/api/packets/pcap", params={"record": f["id"], "keys": False}).content
    assert plain_[:4] == bytes.fromhex("d4c3b2a1") and b"TRAFFIC" not in plain_
    if tshark := shutil.which("tshark"):  # the judge that counts, where it is installed
        for name in ("open", "old"):
            c = owner.get("/api/packets/pcap", params={"record": flows[name]["id"]}).content
            out = subprocess.run([tshark, "-r", "-", "-Y", "http.request", "-T", "fields", "-e", "http.request.uri"], input=c, capture_output=True, check=True).stdout
            assert out.split() == [b"/v1/me?x=1", b"/up"], name


def test_keys_from_the_phone_open_what_comes_later(owner, phone):
    (wire, log), f = talk(SAY), flow(1)
    packets, run_ = cut(wire), str(uuid.uuid4())
    with Stream(phone, headers=LAB) as s:
        plain_ = contents(run_, 1, [(1, *p) for p in packets[:10]], flows=[f])
        line, _, rest = plain_.partition(b"\n")
        s.push(json.dumps(json.loads(line) | {"keys": [*log.splitlines(), "junk", 7]}).encode() + b"\n" + rest)
        assert s.answer()["have"] == 1
        s.send(run_, 2, [(1, *p) for p in packets[10:]])
    inside("from backchatter import keylog", "await keylog.work()")
    assert next(x for x in owner.get("/api/packets/states", params={"device": phone.device, "state": "open"}).json()["connections"] if x["id"] == f["id"])
    assert opened(owner, f)["requests"][0]["status"] == 200


def test_keys_go_with_their_packets(owner, phone):
    made, fs = [talk(SAY) for _ in range(2)], [flow(1), flow(2)]
    with Stream(phone, headers=LAB) as s:
        s.send(str(uuid.uuid4()), 1, [(n + 1, *p) for n, (w, _) in enumerate(made) for p in cut(w, 42_000 + n)], flows=fs)
    stray = f"CLIENT_RANDOM {'34' * 32} {'ab' * 48}"
    assert give(owner, "\n".join([made[0][1], made[1][1], stray])).json()["opened"] == 2
    randoms = [next(iter(packet_store.read_log(x[1].splitlines())[0]))[0] for x in made] + [bytes.fromhex("34" * 32)]
    left = lambda: {bytes(r["random"]) for r in rows("SELECT random FROM packet_keys")} & set(randoms)  # noqa: E731
    assert left() == set(randoms)
    phone.send([rec("flow", {"app": "a.b"}) | {"id": fs[0]["id"]}])
    assert owner.delete(f"/api/records/{fs[0]['id']}").status_code == 200
    assert left() == set(randoms[1:])
    rows("UPDATE packet_files SET first_us=1, last_us=1")
    rows("UPDATE packet_keys SET at=now()-interval '8 days' WHERE random=%s", randoms[2])
    inside("from backchatter import packet_store", "await packet_store.tidy()")
    assert left() == set()


def test_only_a_proved_browser_on_your_network(owner, phone, services):
    wire, log = talk(SAY)
    f = flow(1)
    with Stream(phone, headers=LAB) as s:
        s.send(str(uuid.uuid4()), 1, [(1, *p) for p in cut(wire, 43_000)], flows=[f])
    give(owner, log)
    paths = [("GET", p) for p in (f"flows/{f['id']}/plain", f"flows/{f['id']}/keylog", f"flows/{f['id']}/state", "states")] + [("POST", "keys")]
    cookie = {"Cookie": "; ".join(f"{k}={v}" for k, v in owner.cookies.items()), "Origin": ORIGIN}
    for method, p in paths:
        ask = lambda h, method=method, p=p: httpx.request(method, f"{services['api']}/api/packets/{p}", headers=h, content=log if method == "POST" else None).status_code  # noqa: E731
        assert ask({**LAB, **cookie}) == 200, p
        assert ask({**LAB, "Origin": ORIGIN}) == 401
        assert ask({**LAB, **cookie, "X-BC-Route": "front", "Host": "backchatter.example.com"}) == 403
    rows("UPDATE browsers SET proved=now()-interval '6 minutes'")
    try:
        assert {owner.request(m, f"/api/packets/{p}", content=log if m == "POST" else None).status_code for m, p in paths} == {428}
    finally:
        rows("UPDATE browsers SET proved=now()")


def test_an_import_of_5_mb_is_quick(owner):
    line = lambda: f"CLIENT_RANDOM {os.urandom(32).hex()} {os.urandom(48).hex()}"  # noqa: E731
    text = "\n".join(line() for _ in range(28_000))
    r = give(owner, text)
    assert len(text) > 4_900_000 and r.json()["lines"] == r.json()["waiting"] == 28_000 and r.elapsed.total_seconds() < 15
