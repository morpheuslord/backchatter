"""What a hostile site can put into a connection to make opening it expensive. Each takes little time and memory now."""

import asyncio
import gzip
import multiprocessing
import struct
import threading
import time
from functools import lru_cache
from pathlib import Path

import httpx
import pytest
import uvicorn
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from fastapi import FastAPI, Request
from hpack import Encoder

from backchatter import auth, keylog, opener, packets, plain, tls

from .conftest import free_port
from .packet_phone import tcp
from .test_keylog import SAY, cut, frame, secrets
from .tls_talk import talk

MB = 1024 * 1024


def cost(f, *a):
    """What it returns, its seconds, and the megabytes it needed. In a process of its own, so nothing else counts."""
    fork = multiprocessing.get_context("fork")
    mine, its = fork.Pipe(False)

    def go():
        Path("/proc/self/clear_refs").write_text("5")  # the peak starts here
        rss = lambda: int(next(x for x in Path("/proc/self/status").read_text().splitlines() if x.startswith("VmHWM")).split()[1]) / 1024
        before, t = rss(), time.monotonic()
        out = f(*a)
        its.send((out, time.monotonic() - t, rss() - before))

    p = fork.Process(target=go)
    p.start()
    its.close()
    try:
        assert mine.poll(60), "still running"
        return mine.recv()
    finally:
        p.kill()
        p.join()


def cheap(f, *a, seconds=4, megabytes=400):
    out, took, grown = cost(f, *a)
    assert took < seconds and grown < megabytes, f"{took:.1f} s, {grown:.0f} MB"
    return out


def said(up: bytes, down: bytes) -> tuple:
    """Protocol, note, and the number of requests, header lines and turns."""
    r = plain.read([tls.Part(1, up)], [tls.Part(1, down)])
    return r["protocol"], r["note"], len(r["requests"]), sum(len((x[s] or {"headers": []})["headers"]) for x in r["requests"] for s in ("req", "res")), len(r["turns"])


# Reading ----------------------------------------------------------------------------------------


def test_many_tiny_answers():
    tiny = b"HTTP/1.1 204 N\r\n\r\n"
    assert cheap(said, b"GET / HTTP/1.1\r\n\r\n" * 44_000, tiny * 44_000, seconds=2)[:3] == ("HTTP/1.1", "", 44_000)
    _, note, n, _, _ = cheap(said, b"", tiny * (32 * MB // len(tiny)))
    assert note == plain.ENOUGH and n == plain.MESSAGES
    # The same with header lines, chunks and answers that only announce another
    _, note, _, lines, _ = cheap(said, b"", (b"HTTP/1.1 204 N\r\n" + b"a\r\n" * 80_000 + b"\r\n") * 100)
    assert note == plain.ENOUGH and lines <= plain.LINES
    assert cheap(said, b"", b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n" + b"1\r\na\r\n" * (5 * MB))[2] == 1
    assert cheap(said, b"GET / HTTP/1.1\r\n\r\n", b"HTTP/1.1 100 N\r\n\r\n" * MB)[1] == plain.ENOUGH


def test_headers_that_stand_for_many():
    e = Encoder()
    first = frame(1, 4, 1, e.encode([(":status", "200"), ("x", "y" * 4000)]))
    bomb = first + b"".join(frame(1, 4, 1, b"\xbe" * 60) for _ in range(MB // 69))
    _, note, n, lines, _ = cheap(said, plain.PREFACE, bomb, seconds=2, megabytes=200)
    assert note == plain.ENOUGH and n == 1 and lines * 4000 < plain.HEADERS + 300_000
    # One block that goes over the limit for a single one
    assert "could not be read any further" in cheap(said, plain.PREFACE, first + frame(1, 4, 3, b"\xbe" * 100_000))[1]
    # Small literals, for each of which the decoder copies the rest of its block
    block = b"\0\1a\0" * 7000 + b"\0\1a\x7f\x00" + b"z" * 127
    assert cheap(said, plain.PREFACE, frame(1, 4, 1, block) * 1100, seconds=6)[1] == plain.ENOUGH
    # A table as large as they like, filled with small entries
    grow = b"\x3f\xe1\xff\xff\x07"  # 16 MB
    assert cheap(said, plain.PREFACE, frame(1, 4, 1, grow + b"\x40\1a\1b" * 1000) * 2000)[1]
    # Streams without end, empty frames, and a number of thousands of digits where an index belongs
    assert cheap(said, plain.PREFACE, b"".join(frame(1, 5, 2 * i + 1, b"\x88") for i in range(2 * MB)))[1:3] == (plain.ENOUGH, plain.MESSAGES)
    assert cheap(said, plain.PREFACE, frame(1, 4, 1, b"\x88") + frame(0, 0, 1) * (3 * MB), seconds=8)[2] == 1
    assert "could not be read" in cheap(said, plain.PREFACE, frame(1, 4, 1, b"\xff" * 20_000 + b"\1") * 20)[1]


def test_a_header_block_in_many_frames():
    for load in (b"", b"a", b"a" * 1000):
        flood = frame(1, 0, 1, b"\x88") + frame(9, 0, 1, load) * (12 * MB // (9 + len(load)))
        _, note, _, _, _ = cheap(said, plain.PREFACE, flood)
        assert note == (plain.ENOUGH if load else "")
    # As it should be, it is still put together
    block = Encoder().encode([(":status", "200"), ("x", "y" * 50_000)])
    parts = [block[i:i + 100] for i in range(0, len(block), 100)]
    assert said(plain.PREFACE, frame(1, 0, 1, parts[0]) + b"".join(frame(9, 0, 1, x) for x in parts[1:-1]) + frame(9, 4, 1, parts[-1]))[2:4] == (1, 2)


@pytest.mark.parametrize("line", [b"200\x01OK", b"2000", b"20", b"/x", b"\xb2\xb3\xb9 OK"])
def test_odd_status_lines(line):
    r = plain.read([tls.Part(1, b"GET / HTTP/1.1\r\n\r\n")], [tls.Part(1, b"HTTP/1.1 " + line + b"\r\n\r\n")])
    assert r["requests"][0]["status"] == (200 if b"\x01" in line else None)
    r = plain.read([tls.Part(1, b"HTTP/1.1 200 OK\r\n\r\n")], [tls.Part(1, b"GET /x HTTP/1.1\r\n\r\n")])  # each where the other belongs
    assert r["protocol"] == "bytes" and len(r["turns"]) == 2


@pytest.mark.parametrize("status", ["9" * 5000, "²00", "", "20", "-20", "2000"])
def test_odd_status_fields(status):
    r = plain.read([tls.Part(1, plain.PREFACE)], [tls.Part(1, frame(1, 5, 1, Encoder().encode([(":status", status.encode("latin1"))])))])
    assert r["requests"][0]["status"] is None


def test_packed_many_times():
    assert plain.show(b"x" * 50, ",".join(["gzip"] * 10_000))["note"] == "Packed too many times"
    bomb = gzip.compress(bytes(200 * MB))
    assert cheap(plain.show, bomb, "gzip", megabytes=50)["unpacked"] <= plain.UNPACKED


# Opening ----------------------------------------------------------------------------------------


@lru_cache
def real() -> tuple[list, dict]:
    wire, log = talk(SAY, suite13="TLS_AES_128_GCM_SHA256")
    return wire, secrets(log)


def sealed(key: tls.Key13, seq: int, data: bytes, kind: int) -> bytes:
    head = b"\x17\3\3" + struct.pack(">H", len(data) + 17)
    return head + AESGCM(tls.grow(key.secret, "key", 16, key.algorithm)).encrypt(tls.xor(key.iv, seq), data + bytes([kind]), head)


def opened(wire, lose: int | None = None, keys: dict | None = None) -> tuple:
    p = cut(wire, mss=60_000)
    if lose is not None:
        del p[lose]
    o = tls.decrypt([(t, len(x), x) for t, x in p], keys or real()[1])
    return o.state, o.why, b"".join(x.data for x in o.up), b"".join(x.data for x in o.down)


def hostile(data: bytes) -> list:
    return [*real()[0], ("down", data)]


def test_places_that_look_like_a_record():
    place = b"\x17\3\3\0\x20" + b"x" * 27
    wire = [*hostile(b"gone" * 15_000), ("down", place * 20_000)]
    gone = next(i for i, (_, p) in enumerate(cut(wire, mss=60_000)) if b"gonegone" in p)
    state, why, up, down = cheap(opened, wire, gone)
    assert (state, why) == ("heavy", tls.ENOUGH) and b"POST /up" in up and b"204 No Content" in down  # what came before is there
    # Long ones, each overlapping the next, behind many gaps
    place = b"\x17\3\3\x40\0"
    wire = hostile(b"".join(place * 12_000 for _ in range(200)))
    p = cut(wire, mss=60_000)
    p = p[:gone] + p[gone + 1::2]
    assert cheap(lambda: tls.decrypt([(t, len(x), x) for t, x in p], real()[1]).state) == "heavy"


def test_new_keys_without_end():
    key = tls.Key13(real()[1]["SERVER_TRAFFIC_SECRET_0"], 0x1301)
    start = sum(1 for w, d in real()[0] if w == "down")
    # The server's next number isn't known here, so the record follows at every number it could have
    many = b"\x18\0\0\1\0" * 3000
    wire = real()[0]
    seq = next(n for n in range(start + 20) if opened([*wire, ("down", sealed(key, n, b"more", 23))])[3].endswith(b"more"))
    assert opened([*wire, ("down", sealed(key, seq, b"\x18\0\0\1\0", 22) + sealed(key.next(), 0, b"again", 23))])[3].endswith(b"again")
    state, why, _, down = cheap(opened, [*wire, ("down", sealed(key, seq, many, 22) * 2000)])
    assert (state, why) == ("heavy", tls.ENOUGH) and b"204 No Content" in down


def test_records_without_end():
    for tiny in (b"\x14\3\3\0\0", b"\x17\3\3\0\0", b"\x15\3\3\0\1a"):
        assert cheap(opened, hostile(tiny * (32 * MB // len(tiny))), seconds=6)[0] in ("heavy", "misfit")
    # Early data that no key opens, before a hello that never comes, and a hello in pieces of nothing
    keys = {k: v for k, v in real()[1].items() if "HANDSHAKE" not in k} | {"SERVER_TRAFFIC_SECRET_0": bytes(32)}
    assert cheap(opened, hostile(b"\x17\3\3\0\x20" + b"x" * 32) + [("down", (b"\x17\3\3\0\x20" + b"x" * 32) * MB)], None, keys)[0] == "misfit"
    flood = [(i, 1400, tcp("10.0.0.2", 5, "1.1.1.1", 443, "PA" if i else "S", b"\x14\3\3\0\0" * 280 if i else b"", seq=0 if not i else 1 + (i - 1) * 1400)) for i in range(3000)]
    assert cheap(tls.look, flood, seconds=2)[0] in ("other", "nostart")


def test_names_the_database_takes():
    first = cut(real()[0], mss=60_000)
    b = bytearray(first[3][1])
    at = b.index(b"a.example")
    b[at:at + 9] = b"a\0b\xff c\ndE"
    state, _, random, name, _ = tls.look([(1, len(x), bytes(x)) for x in (first[0][1], b)])
    assert state == "missing" and random and name == "a?b??c?de"


def test_one_packet_taken_apart():
    full = tcp("10.0.0.2", 5, "1.1.1.1", 443, "PA", b"\x17\3\3\0\0" * 13_000)
    t = time.monotonic()
    assert all(len(packets.parse(full, full=True)["layers"]) < 110 for _ in range(100)) and time.monotonic() - t < 1
    assert packets.dns(bytes(5) + b"\1" + bytes(6) + b"\1a" * 30_000 + b"\0") is None


# The process ------------------------------------------------------------------------------------


def stored(wire) -> bytes:
    return b"".join(tls.HEAD.pack(1, t, len(p), len(p)) + p for t, p in cut(wire))


VIEW = {"skip": 0, "one": None}


def started(monkeypatch) -> list:
    """Every process `opener` starts from here on."""
    out, real_one = [], asyncio.create_subprocess_exec

    async def spy(*a, **k):
        out.append((await real_one(*a, **k), a, k))
        return out[-1][0]

    monkeypatch.setattr(asyncio, "create_subprocess_exec", spy)
    return out


def test_what_the_process_answers(monkeypatch):
    ran = started(monkeypatch)
    wire, keys = real()
    r = asyncio.run(opener.run(stored(wire), keys, VIEW))
    assert (r["state"], r["protocol"], [x["status"] for x in r["requests"]]) == ("open", "HTTP/1.1", [200, 204])
    assert asyncio.run(opener.run(stored(wire), keys, {"skip": 0, "one": 7})) | {"found": None} == asyncio.run(opener.run(stored(wire), keys, {"skip": 0, "one": 7}))
    # Nothing secret where another process could read it
    _, a, k = ran[0]
    assert not any(v.hex() in repr((a, k["env"])) for v in keys.values()) and set(k["env"]) == {"PATH", "PYTHONPATH"} and k["stderr"] == asyncio.subprocess.DEVNULL
    # The worst of the above, all the way
    r = asyncio.run(opener.run(stored([*wire, ("down", b"\x14\3\3\0\0" * (5 * MB))]), keys, VIEW))
    assert r["state"] == "heavy" and len(r["requests"]) == 2
    assert asyncio.run(opener.run(b"broken", keys, VIEW))["state"] == "misfit"


def test_it_is_killed_when_it_runs_over(monkeypatch):
    ran = started(monkeypatch)
    monkeypatch.setattr(opener, "SECONDS", 1.5)
    t = time.monotonic()
    assert asyncio.run(opener.run(bytes(20 * MB), None, VIEW, ("-c", "import time; time.sleep(60)"))) == opener.GIVEN_UP
    assert time.monotonic() - t < 4 and ran[0][0].returncode == -9
    # What it said until then stays
    half = 'import time; print(\'{"state": "open", "why": ""}\\n{"requests": [\', end="", flush=True); time.sleep(60)'
    assert asyncio.run(opener.run(b"", None, VIEW, ("-c", half))) == {"state": "open", "why": "", "note": plain.ENOUGH}
    # Endless answers stop too
    monkeypatch.setattr(opener, "ANSWER", MB)
    assert asyncio.run(opener.run(b"", None, None, ("-c", "while True: print('x' * 99)")))["state"] == "heavy"


def test_its_memory_and_reach_are_limited():
    inside = "from backchatter import opener; opener.seal(); "
    monster = inside + "x = bytearray(1100 * 1024 * 1024); opener.say({'state': 'open', 'why': ''})"
    assert asyncio.run(opener.run(b"", None, None, ("-c", monster))) == opener.GIVEN_UP
    for reach in ("open('/etc/passwd')", "__import__('socket').socket()", "__import__('os').fork() and 0 or __import__('subprocess').run(['/bin/true'])"):
        code = inside + f"ok = 'reached'\ntry: {reach}\nexcept OSError: ok = 'refused'\nopener.say({{'state': ok, 'why': ''}})"
        r = asyncio.run(opener.run(b"", None, None, ("-c", code)))
        assert r["state"] in ("refused", "heavy"), reach
    limits = inside + "import resource as r; opener.say({'state': [r.getrlimit(x)[0] for x in (r.RLIMIT_CORE, r.RLIMIT_CPU, r.RLIMIT_AS, r.RLIMIT_NOFILE)], 'why': ''})"
    assert asyncio.run(opener.run(b"", None, None, ("-c", limits)))["state"] == [0, opener.SECONDS, opener.MEMORY, 0]


def test_it_is_killed_when_the_page_goes_away(monkeypatch):
    """Over a real connection and through the same middleware as the service."""
    ran, app, port = started(monkeypatch), FastAPI(), free_port()
    app.middleware("http")(auth.keep_cookie)

    @app.get("/")
    async def page(request: Request):
        return await keylog.wanted(request, opener.run(b"", None, None, ("-c", "import time; time.sleep(60)")))

    server = uvicorn.Server(uvicorn.Config(app, host="127.0.0.1", port=port, log_level="critical"))
    thread = threading.Thread(target=server.run, daemon=True)
    thread.start()
    while not server.started:
        time.sleep(.05)
    try:
        with pytest.raises(httpx.ReadTimeout):
            httpx.get(f"http://127.0.0.1:{port}/", timeout=1.5)
        end = time.monotonic() + 3
        while ran[0][0].returncode is None and time.monotonic() < end:
            time.sleep(.05)
        assert ran[0][0].returncode == -9
    finally:
        server.should_exit = True
        thread.join(10)


def test_answers_are_kept_for_a_while(monkeypatch):
    monkeypatch.setattr(opener, "KEPT", 1000)
    opener._kept.clear()
    opener.keep(("a",), {"x": 1})
    assert opener.known(("a",)) == {"x": 1} and opener.known(("b",)) is None
    opener.keep(("b",), {"x": "y" * 995})
    assert opener.known(("a",)) is None and sum(len(x) for _, x in opener._kept.values()) <= 1000
    opener.keep(("c",), {"x": 1})
    monkeypatch.setattr(opener, "FOR", -1)
    assert opener.known(("c",)) is None and not opener._kept
