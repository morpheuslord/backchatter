"""Whole packets: the stream from the phone, what the owner sees, and what is deleted."""

import json
import os
import struct
import time
import uuid

import httpx
import pytest
import websockets.exceptions

from backchatter import packets as look

from .conftest import LAB, ORIGIN, inside
from .packet_phone import PHONE, Stream, contents, frame, hello, ip, question, reached, record, tcp, udp, us
from .phone import now, rec, uuid7

APP, NET = "com.example.packets", "203.0.113.7"


@pytest.fixture
def stream(phone):
    with Stream(phone, headers=LAB) as s:
        yield s


def flow(n: int, host: str | None = "a.example") -> dict:
    return {"n": n, "id": uuid7(), "app": APP, "host": host}


def page(owner, f, **params) -> dict:
    r = owner.get(f"/api/packets/flows/{f['id']}/list", params=params)
    assert r.status_code == 200, r.text
    return r.json()


def read_pcap(data: bytes) -> list[tuple[int, int, bytes]]:
    magic, major, minor, _, _, _, link = struct.unpack_from("<IHHiIII", data)
    assert (magic, major, minor, link) == (0xA1B2C3D4, 2, 4, 101)
    out, at = [], 24
    while at < len(data):
        s, u, kept, real = struct.unpack_from("<IIII", data, at)
        out.append((s * 1_000_000 + u, real, data[at + 16:at + 16 + kept]))
        at += 16 + kept
    assert at == len(data)
    return out


def rows(sql: str, *args) -> list[dict]:
    import psycopg
    from psycopg.rows import dict_row
    with psycopg.connect(os.environ["DATABASE_URL"], autocommit=True, row_factory=dict_row) as c:
        r = c.execute(sql, args)
        return r.fetchall() if r.description else []


def files() -> dict[int, int]:
    return {int(f.split(".")[0]): os.path.getsize(f"{os.environ['DATA_DIR']}/packets/{f}") for f in os.listdir(f"{os.environ['DATA_DIR']}/packets")}


def test_a_connection_from_start_to_end(owner, phone, stream):
    run, f, other, t = str(uuid.uuid4()), flow(5, None), flow(6), us()
    up = lambda flags, data=b"": tcp(PHONE, 40000, NET, 443, flags, data)  # noqa: E731
    down = lambda flags, data=b"": tcp(NET, 443, PHONE, 40000, flags, data)  # noqa: E731
    sent = [up("S"), down("SA"), up("A"), up("PA", hello(1, "a.example")), down("PA", hello(2) + record(20, b"\1") + record(23, bytes(900))), up("PA", record(23, b"x" * 3000)[:1300])]
    a = stream.send(run, 1, [(5, t + i, p) for i, p in enumerate(sent[:3])] + [(6, t + 9, udp(PHONE, 999, "1.1.1.1", 53, question("a.example")))], flows=[f, other])
    assert a["run"] == run and a["have"] == 1 and "full" not in a
    assert {x["id"]: x["packets"] for x in owner.get("/api/packets/open").json() if x["app"] == APP}[f["id"]] == 3
    f["host"] = "a.example"
    assert stream.send(run, 2, [(5, t + 1000 + i, p) for i, p in enumerate(sent[3:])], flows=[f], lost=12)["have"] == 2
    got = page(owner, f)
    assert [p["out"] for p in got["packets"]] == [True, False, True, True, False, True]
    assert [p["at"] for p in got["packets"]] == [t, t + 1, t + 2, t + 1000, t + 1001, t + 1002]
    assert [p["length"] for p in got["packets"]] == [len(p) for p in sent]
    assert got["packets"][1]["flags"] == ["SYN", "ACK"] and got["packets"][3]["summary"] == "TLS client hello"
    assert got["packets"][4]["summary"] == "TLS server hello, change cipher spec, application data"
    assert got["gaps"] == [{"before": got["packets"][3]["id"], "lost": 12}] and not got["more"]
    assert page(owner, other)["packets"][0]["summary"] == "DNS question, a.example"
    one = owner.get(f"/api/packets/one/{got['packets'][0]['id']}").json()
    assert bytes.fromhex(one["hex"]) == sent[0]
    layers = {x["name"]: x["fields"] for x in one["layers"]}
    assert layers["IPv4"]["From"] == PHONE and layers["TCP"]["To port"] == 443 and "window scale 7" in layers["TCP"]["Options"]
    # The record comes last. Then the connection isn't open any more, and its packets stay with it.
    assert phone.send([rec("flow", {"app": APP, "host": "a.example", "ip": NET}) | {"id": f["id"]}]).json()["stored"] == 1
    assert f["id"] not in [x["id"] for x in owner.get("/api/packets/open").json()]
    about = owner.get(f"/api/packets/flows/{f['id']}").json()
    assert about["packets"] == about["stored"] == 6 and about["ended"] and about["host"] == "a.example" and not about["waiting"]
    assert owner.get(f"/api/packets/flows/{uuid.uuid4()}").json()["packets"] == 0
    # Nothing of it can be searched
    assert not any("hello" in json.dumps(x) for x in owner.get("/api/search", params={"q": "client hello"}).json())


def test_order_duplicates_and_reconnecting(owner, phone):
    run, f, t = str(uuid.uuid4()), flow(1), us()
    sent = {i: contents(run, i, [(1, t + i * 10 + k, udp(PHONE, 1000, NET, 9, bytes([i, k]))) for k in range(3)], flows=[f] if i == 1 else []) for i in range(1, 8)}
    assert reached(phone, run) == 0
    with Stream(phone, headers=LAB) as s:
        for i in (1, 2, 5, 2, 1):
            s.push(sent[i])
        assert {s.answer()["have"] for _ in range(5)} <= {1, 2}
    assert reached(phone, run) == 2
    assert owner.get(f"/api/packets/flows/{f['id']}").json()["waiting"]
    with Stream(phone, headers=LAB) as s:  # a new connection goes on from there
        for i in (4, 3, 6, 7):
            s.push(sent[i])
        assert [s.answer() for _ in range(4)][-1]["have"] == 7
        s.push(b"")  # a sign of life
        assert list(s.answer()) == ["id"]
    assert reached(phone, run) == 7
    got = page(owner, f)["packets"]
    assert [p["at"] for p in got] == [t + i * 10 + k for i in range(1, 8) for k in range(3)]
    assert not owner.get(f"/api/packets/flows/{f['id']}").json()["waiting"]
    # Pages, forwards and backwards, cut anywhere
    ids = [p["id"] for p in got]
    for size in (1, 2, 4, 20, 21):
        seen, after = [], None
        while True:
            x = page(owner, f, limit=size, **({"after": after} if after else {}))
            seen += [p["id"] for p in x["packets"]]
            if not x["more"]:
                break
            after = seen[-1]
        assert seen == ids
        seen, before = [], None
        while True:
            x = page(owner, f, limit=size, **({"before": before} if before else {"end": True}))
            seen = [p["id"] for p in x["packets"]] + seen
            if not x["more"]:
                break
            before = seen[0]
        assert seen == ids
    assert page(owner, f, after=ids[-1]) == {"packets": [], "gaps": [], "more": False}


def test_gaps_show_once_whatever_the_page(owner, stream):
    run, f, t = str(uuid.uuid4()), flow(1), us()
    for i in range(1, 7):
        stream.send(run, i, [(1, t + i, udp(PHONE, 1, NET, 9, b"x"))] if i != 4 else [], flows=[f] if i == 1 else [], lost={1: 99, 3: 12, 4: 5, 5: 1}.get(i, 0))
    want = [("3", 12), ("5", 6)]  # what was lost before the connection began isn't its own
    for size in (1, 2, 3, 50):
        for back in (False, True):
            seen, at = [], None
            while True:
                x = page(owner, f, limit=size, **({"before" if back else "after": at} if at else {"end": back}))
                seen += [(g["before"].split(".")[2], g["lost"]) for g in x["gaps"]]
                if not x["more"]:
                    break
                at = x["packets"][0 if back else -1]["id"]
            assert sorted(seen) == want, (size, back)


def test_have_moves_past_messages_the_phone_gave_up(phone, stream):
    run = str(uuid.uuid4())
    packet = lambda: [(1, us(), udp(PHONE, 1, NET, 9, b"x"))]
    assert stream.send(run, 1, packet())["have"] == 1
    assert stream.send(run, 5, packet())["have"] == 1  # 2 to 4 may still come
    assert stream.send(run, 9, packet(), skipped=3, lost=40)["have"] == 1
    assert stream.send(run, 4, packet(), skipped=2)["have"] == 9
    assert stream.send(run, 3, packet())["have"] == 9
    for wrong in (10, -1, "2", 1e999):
        assert "error" in stream.send(run, 10, packet(), skipped=wrong)
    assert stream.send(run, 10, packet())["have"] == 10


def test_two_runs_at_once(owner, phone):
    runs, t = [str(uuid.uuid4()) for _ in range(2)], us()
    f = [flow(1, "old.example"), flow(1, "new.example")]
    with Stream(phone, headers=LAB) as a, Stream(phone, headers=LAB) as b:
        for i in range(1, 21):
            new = contents(runs[1], i, [(1, t + i, udp(PHONE, 2, NET, 9, b"new"))], flows=[f[1]] if i == 1 else [])
            a.push(contents(runs[0], i, [(1, t - 3_600_000_000 + i, udp(PHONE, 1, NET, 9, b"old"))], flows=[f[0]] if i == 1 else []))
            b.push(new)
            if i % 4 == 0:  # the same message on both, as after a connection that seemed lost
                a.push(new)
                a.answer()
            a.answer(), b.answer()
    assert [reached(phone, r) for r in runs] == [20, 20]
    for x, word in zip(f, (b"old", b"new"), strict=True):
        got = page(owner, x)["packets"]
        assert len(got) == 20 and bytes.fromhex(owner.get(f"/api/packets/one/{got[0]['id']}").json()["hex"]).endswith(word)


def test_what_does_not_fit_is_not_stored(phone, services):
    run = str(uuid.uuid4())
    with Stream(phone, headers=LAB) as s:
        good = contents(run, 1, [(1, us(), b"E" * 40)])
        for bad in (good[:-1], good + b"x", b"{}\n", b"nonsense", contents(run, 0, []), contents(run, 1, [(1, us(), b"E" * 40, 3)]), contents("x", 1, [])):
            s.push(bad)
            assert "not stored" in s.answer()["error"]
        assert reached(phone, run) == 0
        s.push(good)  # the others don't hold it up
        assert s.answer()["have"] == 1
        s.ws.send(b"\0\2{}junk")
        assert "error" in json.loads(s.ws.recv())
        with pytest.raises(websockets.exceptions.ConnectionClosed):
            s.ws.recv()
    # A message signed for the live copy is no packet message, and a stranger gets nowhere
    import websockets.sync.client as ws
    with pytest.raises((websockets.exceptions.InvalidStatus, websockets.exceptions.ConnectionClosed)):
        with ws.connect(services["ingest"].replace("http", "ws") + "/ingest/v1/packets", additional_headers={**LAB, **phone.headers("live", "x", now())}) as c:
            c.recv()


def test_forged_and_swapped_chunks_are_refused(owner, phone, stream):
    run, f, t = str(uuid.uuid4()), flow(1), us()
    for i in (1, 2, 3):
        stream.send(run, i, [(1, t + i, tcp(PHONE, 1, NET, 80, "PA", b"GET /secret-%d HTTP/1.1\r\n" % i))], flows=[f] if i == 1 else [])
    assert page(owner, f)["packets"][1]["summary"] == "GET /secret-2 HTTP/1.1"
    c = rows("SELECT c.* FROM packet_chunks c JOIN packet_flows f ON f.run=c.run AND f.n=c.flow WHERE f.record=%s ORDER BY seq", f["id"])
    path = f"{os.environ['DATA_DIR']}/packets/{c[0]['file']}.bin"
    with open(path, "r+b") as h:
        before = h.read()
        assert b"secret" not in before and os.stat(path).st_mode & 0o77 == 0
        part = [before[x["pos"]:x["pos"] + x["size"]] for x in c]
        for at, data in ((c[0]["pos"], part[1]), (c[2]["pos"] + 20, b"\0" * 8)):  # message 2 in the place of 1, and a changed byte
            h.seek(at)
            h.write(data)
            h.flush()
            r = owner.get(f"/api/packets/flows/{f['id']}/list")
            assert r.status_code == 409 and "damaged" in r.json()["detail"]
            h.seek(0)
            h.write(before)
            h.flush()
    assert len(page(owner, f)["packets"]) == 3


def test_only_a_proved_browser_on_your_network(owner, services, stream):
    f = flow(1)
    stream.send(str(uuid.uuid4()), 1, [(1, us(), udp(PHONE, 1, NET, 9, b"x"))], flows=[f])
    ident = page(owner, f)["packets"][0]["id"]
    paths = [f"flows/{f['id']}/list", f"one/{ident}", f"pcap?record={f['id']}"]
    cookie = {"Cookie": "; ".join(f"{k}={v}" for k, v in owner.cookies.items()), "Origin": ORIGIN}
    for p in paths:
        url = f"{services['api']}/api/packets/{p}"
        assert httpx.get(url, headers={**LAB, **cookie}).status_code == 200
        assert httpx.get(url, headers=LAB).status_code == 401
        r = httpx.get(url, headers={**LAB, **cookie, "X-BC-Route": "front", "Host": "backchatter.example.com"})
        assert r.status_code == 403 and "own network" in r.json()["detail"]
    rows("UPDATE browsers SET proved=now()-interval '6 minutes'")
    try:
        assert {owner.get(f"/api/packets/{p}").status_code for p in paths} == {428}
        assert owner.put("/api/packets/storage", json={"days": 7, "bytes": 20_000_000_000}).status_code == 428
        assert owner.get(f"/api/packets/flows/{f['id']}").json()["packets"] == 1  # counts are like the rest of the page
    finally:
        rows("UPDATE browsers SET proved=now()")


def test_pcap(owner, stream):
    run, a, b, t = str(uuid.uuid4()), flow(1), flow(2), (us() - 86_400_000_000) // 1_000_000 * 1_000_000
    sent = []
    for i in range(1, 6):
        part = [(1 + k % 2, t + i * 1_000_000 + k * 1000, udp(PHONE, 5 + k % 2, NET, 9, bytes(k))) for k in range(50)]
        sent += part
        stream.send(run, i, part + [(1, t + i * 1_000_000 + 60_000, b"E" * 60, 1400)], flows=[a, b] if i == 1 else [])
        sent.append((1, t + i * 1_000_000 + 60_000, b"E" * 60, 1400))
    want = [(p[1], p[3] if len(p) > 3 else len(p[2]), p[2]) for p in sent]
    get = lambda **q: owner.get("/api/packets/pcap", params=q)  # noqa: E731
    when = lambda x: f"{time.strftime('%Y-%m-%dT%H:%M:%S', time.gmtime(x / 1e6))}Z"  # noqa: E731
    assert read_pcap(get(record=a["id"]).content) == [w for w, p in zip(want, sent, strict=True) if p[0] == 1]
    r = get(since=when(t), until=when(t + 60_000_000))
    assert read_pcap(r.content) == want and "attachment" in r.headers["content-disposition"]
    assert read_pcap(get(since=when(t + 2_000_000), until=when(t + 3_000_000)).content) == want[51:102]
    n = get(since=when(t), until=when(t + 60_000_000), check=True).json()
    assert n == {"packets": len(want), "bytes": len(r.content) - 24, "keys": 0}
    assert get(since=when(t - 9e9), until=when(t - 8e9)).status_code == 404 and get().status_code == 400
    assert owner.get("/api/auth/access").json()["log"][0]["what"] == "Downloaded packets"


def test_open_pages_hear_about_it(owner, phone, services, stream):
    cookie = {"Cookie": "; ".join(f"{k}={v}" for k, v in owner.cookies.items())}
    run, f, heard = str(uuid.uuid4()), flow(1), []
    with httpx.stream("GET", services["api"] + "/api/live", headers={**LAB, **cookie}, timeout=20) as s:
        lines = s.iter_lines()
        next(x for x in lines if "hello" in x)
        start = time.monotonic()
        for i in range(1, 61):
            stream.send(run, i, [(1, us(), udp(PHONE, 1, NET, 9, bytes(100)))], flows=[f] if i == 1 else [])
            time.sleep(0.02)
        for x in lines:
            m = json.loads(x[6:]) if x.startswith("data: ") else {}
            if m.get("type") == "packets" and any(y["id"] == f["id"] for y in m["flows"]):
                heard.append(next(y for y in m["flows"] if y["id"] == f["id"]))
                if heard[-1]["packets"] == 60:
                    break
    assert heard[-1]["bytes"] == 60 * 128 and heard[-1]["app"] == APP
    assert 2 <= len(heard) <= (time.monotonic() - start) * 2 + 2


def test_speed(owner, phone, services):
    """200 MB in 1 MB messages, 8 on their way at once."""
    run, f, body = str(uuid.uuid4()), flow(1), os.urandom(4_000_000)
    f2, t = flow(2), us()
    head, ready = tcp(NET, 443, PHONE, 40000, "A", bytes(1360))[:40], []
    for i in range(1, 201):
        ready.append(frame(phone, contents(run, i, [(1 + k % 2, t + i * 1000 + k, head + body[(i * 740 + k) * 1360 % 3_900_000:][:1360]) for k in range(740)], flows=[f, f2] if i == 1 else [])))
    size = sum(len(x[2]) for x in ready)
    with Stream(phone, headers=LAB) as s:
        start, out = time.monotonic(), 0
        for n, (ident, when, data) in enumerate(ready):
            s.sent[ident] = when
            s.ws.send(data)
            if n >= 7:
                out = s.answer()["have"]
        while s.sent:
            out = s.answer()["have"]
        took = time.monotonic() - start
    port = services["ingest"].rsplit(":")[-1].encode()
    status = next(open(f"/proc/{p}/status").read() for p in os.listdir("/proc") if p.isdigit() and b"backchatter.ingest:app\0--port\0" + port in open(f"/proc/{p}/cmdline", "rb").read())
    peak = int(status.split("VmHWM:")[1].split()[0]) // 1024
    print(f"\n{size / 1e6:.0f} MB in {took:.1f} s, {size / 1e6 / took:.0f} MB/s, at most {peak} MB of memory")
    assert peak < 400
    assert out == 200 and size > 200e6 and size / 1e6 / took > 25
    start = time.monotonic()
    assert len(page(owner, f2, end=True)["packets"]) == 200 and time.monotonic() - start < 2
    assert len(read_pcap(owner.get("/api/packets/pcap", params={"record": f["id"]}).content)) == 200 * 370


def test_limits_delete_the_oldest_and_keep_evidence(owner, phone, stream):
    tidy = lambda: inside("from backchatter import packet_store", "await packet_store.tidy()", "await packet_store.sweep()")  # noqa: E731
    setting = lambda days, size: rows("INSERT INTO settings VALUES ('packets', %s) ON CONFLICT (key) DO UPDATE SET value=excluded.value", json.dumps({"days": days, "bytes": size}))  # noqa: E731
    setting(7, 10**9)
    assert owner.put("/api/packets/storage", json={"days": 7, "bytes": 5}).status_code == 422
    run, t, fs = str(uuid.uuid4()), us() - 3 * 86_400_000_000, []
    blob = udp(PHONE, 1, NET, 9, os.urandom(1000))
    rows("UPDATE packet_files SET last_us=1, first_us=1")
    setting(7, 4_000_000)  # files are closed at a twentieth of it
    try:
        for i in range(1, 9):  # 8 files of about 400 KB, each with a connection of its own and one that goes through all
            fs.append(flow(i, f"h{i}.example"))
            a = stream.send(run, i, [(i, t + i * 1_000_000 + k, blob) for k in range(390)] + [(99, t + i * 1_000_000 + 500, blob)], flows=[fs[-1]])
        assert a["have"] == 8
        keep = fs[1]
        phone.send([rec("flow", {"app": APP, "host": x["host"]}, at=t // 1000) | {"id": x["id"]} for x in fs])
        assert owner.patch(f"/api/records/{keep['id']}", json={"evidence": True}).status_code == 200
        tidy()  # everything from the other tests is ages old by now
        mine = {r["file"] for r in rows("SELECT file FROM packet_chunks")}
        assert set(files()) == mine and len(mine) == 8
        setting(7, 2_000_000)
        tidy()
        left = [owner.get(f"/api/packets/flows/{x['id']}").json()["stored"] for x in fs]
        assert left == [0, 390, 0, 0, 0, 390, 390, 390], left
        assert owner.get("/api/packets/storage").json()["evidence"] > 390_000 and sum(files().values()) <= 2_000_000
        assert page(owner, keep, limit=1000)["packets"][0]["length"] == len(blob)  # it was moved and still opens
        assert stream.send(run, 9, [])["full"] is True and reached(phone, run) == 9
        # By age: only evidence is left, until it is released
        setting(1, 10**9)
        tidy()
        assert [owner.get(f"/api/packets/flows/{x['id']}").json()["stored"] for x in fs] == [0, 390] + [0] * 6
        owner.patch(f"/api/records/{keep['id']}", json={"evidence": False})
        tidy()
        assert files() == {} and rows("SELECT * FROM packet_chunks") == []
        assert owner.get(f"/api/packets/flows/{keep['id']}").json()["packets"] == 390  # the page can say that they were deleted
    finally:
        rows("DELETE FROM settings WHERE key='packets'")
        inside("", "await db.redis.delete('packets:full')")


def test_deleting_a_connection_deletes_its_packets(owner, phone, stream):
    run, a, b = str(uuid.uuid4()), flow(1), flow(2)
    stream.send(run, 1, [(1, us(), b"E" * 500), (2, us(), b"E" * 500)], flows=[a, b])
    phone.send([rec("flow", {"app": APP}) | {"id": a["id"]}])
    c = rows("SELECT c.* FROM packet_chunks c JOIN packet_flows f ON f.run=c.run AND f.n=c.flow WHERE f.record=%s", a["id"])[0]
    assert owner.delete(f"/api/records/{a['id']}").status_code == 200
    with open(f"{os.environ['DATA_DIR']}/packets/{c['file']}.bin", "rb") as h:
        h.seek(c["pos"])
        assert h.read(c["size"]) == bytes(c["size"])
    assert owner.get(f"/api/packets/flows/{a['id']}").json()["packets"] == 0 and len(page(owner, b)["packets"]) == 1


def test_packets_taken_apart():
    six = look.parse(ip("fd00::2", "2001:db8::1", 6, tcp("fd00::2", 5, "2001:db8::1", 443, "FA")[40:]), full=True)
    assert six["flags"] == ["FIN", "ACK"] and six["layers"][0]["name"] == "IPv6" and six["dst"] == "2001:db8::1"
    assert look.parse(udp(PHONE, 1, NET, 443, b"\xc3\0\0\0\1" + bytes(20)))["summary"] == "QUIC Initial"
    assert look.parse(ip(PHONE, NET, 1, b"\x08" + bytes(20)))["summary"] == "Echo request"
    assert look.parse(tcp(NET, 443, PHONE, 5, "PA", b"middle of something"))["summary"] == "19 bytes"
    whole = tcp(PHONE, 5, NET, 443, "S", hello(1, "a.example"))
    for i in range(len(whole)):  # cut anywhere, it still gives an answer
        look.parse(whole[:i], full=True)
    for i in range(3000):
        look.parse(bytes([(4 if i % 2 else 6) << 4 | i % 16]) + os.urandom(i % 90), full=True)
