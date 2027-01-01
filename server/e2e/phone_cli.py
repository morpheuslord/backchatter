"""A stand-in phone for the end-to-end run. It pairs, then sends a week of made-up records through the real front door.

    python phone_cli.py pair URL KEY CODE | send | approve NUMBER | live SECONDS | packets SECONDS
"""

import asyncio
import json
import os
import random
import ssl
import struct
import sys
import time
import uuid
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "backend"))
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import x25519

from tests.packet_phone import PHONE, Stream, hello, question, tcp, udp, us
from tests.packet_phone import record as tls
from tests.phone import Phone, now, rec, uuid7
from tests.test_web import BEACON, ook, pcap

STATE = Path(os.environ.get("PHONE_STATE", "/tmp/e2e/phone.json"))
R = random.Random(4)
MIN, HOUR, DAY = 60_000, 3_600_000, 86_400_000
APPS = [("com.shop.app", "Corner Shop", "shopping", ["Google Analytics", "AppsFlyer"]), ("com.weather.now", "Weather Now", "tools", ["Adjust"]),
        ("com.chat.sample", "Sample Chat", "social", []), ("com.android.chrome", "Chrome", "browser", [])]
HOSTS = {"com.shop.app": [("api.shop.example", None), ("img.shop.example", None), ("t.appsflyer.com", "AppsFlyer"), ("www.google-analytics.com", "Google Analytics")],
         "com.weather.now": [("api.weather.example", None), ("app.adjust.com", "Adjust")], "com.chat.sample": [("mqtt.chat.example", None)],
         "com.android.chrome": [("www.wikipedia.org", None), ("news.ycombinator.com", None), ("www.bbc.co.uk", None), ("ads.doubleclick.net", "Google Ads")]}


def save(p: Phone):
    raw = serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()
    STATE.write_text(json.dumps({"url": str(p.http.base_url), "sign": p.sign_key.private_bytes(*raw).decode(), "seal": p.seal_key.private_bytes_raw().hex(), "device": p.device,
                                 "server": p.server.hex(), "contents": p.contents.hex()}))


def load() -> Phone:
    s = json.loads(STATE.read_text())
    p = Phone(os.environ.get("PHONE_URL", s["url"]))
    p.sign_key = serialization.load_pem_private_key(s["sign"].encode(), None)
    p.seal_key = x25519.X25519PrivateKey.from_private_bytes(bytes.fromhex(s["seal"]))
    p.device, p.server, p.contents = s["device"], bytes.fromhex(s["server"]), bytes.fromhex(s["contents"])
    return p


def flow(t, pkg, version="2.1.0", screen=True):
    host, tracker = R.choice(HOSTS[pkg])
    return rec("flow", {"app": pkg, "version": version, "host": host, "ip": f"203.0.113.{R.randrange(1, 250)}", "port": 443, "proto": "tcp", "tls": "1.3", "out": R.randrange(300, 9000),
                        "in": R.randrange(900, 200_000), "ms": R.randrange(40, 4000), "screen": screen, **({"tracker": tracker} if tracker else {}),
                        **({"browser": True} if "chrome" in pkg else {})}, t)


def records(p: Phone) -> list[dict]:
    t, out = now(), []
    for pkg, name, cat, trackers in APPS:
        out.append(rec("app", {"pkg": pkg, "name": name, "version": "2.1.0", "signer": "a1b2" * 16, "installer": "com.android.vending", "category": cat, "trackers": trackers,
                               "permissions": ["INTERNET", "ACCESS_FINE_LOCATION", "READ_CONTACTS"][:R.randrange(1, 4)]}, t - 6 * DAY))
        out += [flow(t - R.randrange(6 * DAY), pkg, "2.0.0" if i % 3 == 0 and "shop" in pkg else "2.1.0", i % 4 != 0) for i in range(90)]
        for d in range(6):
            a = t - d * DAY - R.randrange(4, 9) * HOUR
            out += [rec("app.use", {"app": pkg, "action": "opened"}, a), rec("app.use", {"app": pkg, "action": "closed"}, a + R.randrange(2, 30) * MIN)]
    out.append(rec("app.change", {"pkg": "com.shop.app", "what": "updated", "from": "2.0.0", "to": "2.1.0", "version": "2.1.0"}, t - 3 * DAY))
    s = rec("session", {"name": "Shop checkout", "intent": "What does the shop app send at checkout?", "apps": ["com.shop.app"], "steps": [{"name": "Open the app"}, {"name": "Add to cart"}],
                        "start": t - 50 * MIN, "end": t - 30 * MIN, "quality": {}}, t - 50 * MIN)
    out.append(s)
    for i in range(4):
        out.append(rec("flow", {"app": "com.shop.app", "version": "2.1.0", "host": "x.tracker.io", "out": 900, "in": 120, "tracker": "Example tracker", "screen": i % 2 == 0, "tls": "1.3"},
                       t - 48 * MIN + i * MIN, session=s["id"]))
    for i in range(14):
        at = t - 50 * MIN + i * MIN
        r = rec("http", {"app": "com.shop.app", "version": "2.1.0", "host": "api.shop.example", "method": "POST" if i % 3 else "GET", "path": f"/v2/{['cart', 'search?q=lamp', 'user/me', 'pay'][i % 4]}",
                         "status": 200 if i != 5 else 500, "type": "application/json", "out": 400, "in": 2400, "ms": 80 + i}, at, session=s["id"])
        r["sealed"] = p.contents_of(r["id"], r["at"], {"req": {"headers": {"Accept": "*/*", "Content-Type": "application/json"}, "body": json.dumps({"item": i, "currency": "EUR"})},
                                                       "res": {"headers": {"Content-Type": "application/json"}, "body": json.dumps({"ok": True, "total": i * 3})}})
        out.append(r)
    for h in ("api.shop.example", "t.appsflyer.com", "api.weather.example"):
        out += [rec("cert", {"host": h, "app": "com.shop.app", "subject": f"CN={h}", "issuer": "CN=R11, O=Let's Encrypt", "from": t - 60 * DAY, "to": t + 30 * DAY, "sha256": "ab" * 32, "pinned": h.startswith("api.shop")}, t - DAY),
                rec("server", {"host": h, "ip": "203.0.113.7", "country": "DE", "owner": "Example Hosting", "tls": "1.3"}, t - DAY)]
    route = json.loads(Path(os.environ.get("ROUTE", "/mnt/project-files/server-design/site/data/route.json")).read_text())
    for n in range(30):  # a house: every network heard from the same spot
        out.append(rec("wifi.seen", {"ssid": f"Neighbour {n}", "bssid": f"02:99:00:00:00:{n:02x}", "channel": [1, 6, 11, 36, 149][n % 5], "dbm": -38 - n * 2, "security": "WPA2"}, t - 3 * HOUR, place={"lat": 12.9611, "lon": 77.6387}))
    for i, (lon, lat, dbm, k) in enumerate(route["route"]):
        place = {"lat": lat, "lon": lon}
        at = t - 20 * HOUR + i * 15_000
        out.append(rec("tower.seen", {"radio": "NR" if k % 4 == 0 else "LTE", "mcc": 404, "mnc": 45, "tac": 1201, "cid": 800_000 + k * 256, "dbm": dbm, "operator": "Sample Mobile"}, at, place=place))
        if i % 12 == 0:
            n = i // 12
            out.append(rec("wifi.seen", {"ssid": ["Cafe Guest", "TestLab", "HomeNet-5G", ""][n % 4], "bssid": f"02:11:22:33:{n % 4:02x}:{n % 9:02x}", "channel": [1, 6, 11, 36][n % 4], "dbm": -40 - n,
                                           "security": ["Open", "WPA2", "WPA3", "WPA2"][n % 4]}, at, place=place))
        if i % 20 == 0:
            sats = [{"system": R.choice(["GPS", "GLONASS", "Galileo", "BeiDou"]), "svid": j + 1, "cn0": R.randrange(14, 48), "az": R.randrange(360), "el": R.randrange(5, 88), "used": j % 3 != 0} for j in range(16)]
            out += [rec("sat.seen", {"sats": sats}, at, place=place), rec("sat.fix", {"accuracy_m": 4.2, "ttff_ms": 2400, "satellites": 11}, at, place=place)]
    out += [rec("tower.alert", {"title": "Dropped to 2G", "detail": "The phone moved from LTE to GSM for 3 minutes."}, t - 19 * HOUR, place={"lat": 12.9716, "lon": 77.5946}),
            rec("finding", {"title": "Location sent to an ad company", "detail": "Corner Shop sends coordinates to AppsFlyer on every start.", "severity": "leak", "area": "PRIVACY", "app": "com.shop.app",
                            "target": "t.appsflyer.com", "facts": {"Seen": "14 times"}, "next": "Deny the location permission and compare."}, t - 2 * HOUR),
            rec("finding", {"title": "Cart can be changed without a token", "severity": "stop", "area": "AUTH", "app": "com.shop.app", "target": "api.shop.example", "detail": "POST /v2/cart answers 200 without the authorization header."}, t - HOUR),
            rec("nfc.read", {"type": "NTAG215", "chip": "NTAG215", "uid": "04:a1:b2:c3:d4:e5:f6", "ndef": "0QEMVQNleGFtcGxlLm9yZw==", "locked": False}, t - 5 * HOUR),
            rec("nfc.tag", {"name": "Lab door link", "type": "link", "ndef": "0QEMVQRleGFtcGxlLm9yZw==", "lock": False, "written": 1}, t - 4 * HOUR),
            rec("event", {"title": "Interception started", "detail": "Corner Shop", "app": "com.shop.app"}, t - 52 * MIN),
            rec("tool.run", {"tool": "posture", "title": "Posture check", "detail": "2 of 14 need attention", "new": 1, "gone": 0}, t - 3 * HOUR),
            rec("board.job", {"name": "Wi-Fi survey", "title": "Survey finished", "detail": "13 channels"}, t - 6 * HOUR)]
    zig = [bytes.fromhex("6188") + bytes([i]) + bytes.fromhex("621affff000048020000") + bytes([0x1E, i]) + bytes(8) for i in range(30)]
    for name, form, blob, more in (("Wi-Fi, channel 6", "pcap", pcap(105, [BEACON] * 40), {"channel": 6, "source": "ESP32-P4 board", "frames": 40, "ms": 40_000}),
                                   ("Zigbee, channel 15", "pcap", pcap(195, zig), {"channel": 15, "source": "ESP32-P4 board", "frames": 30, "ms": 30_000}),
                                   ("Remote control", "cu8", ook("101100111000111100001010"), {"freq": 433_920_000, "rate": 250_000, "source": "RTL-SDR", "ms": 900}),
                                   ("Badge message", "ndef", bytes.fromhex("d1010b55046578616d706c652e6f7267"), {"source": "Phone NFC"})):
        out.append(rec("capture", {"name": name, "format": form, **more}, t - R.randrange(2, 30) * HOUR, files=[f"sha256:{p.upload(blob)}"]))
    return out


async def live(p: Phone, seconds: int, scan: bool = False):
    import websockets

    url = str(p.http.base_url).replace("http", "ws", 1).rstrip("/") + "/ingest/v1/live"
    ctx = ssl.create_default_context(cafile=os.environ.get("BC_CA"))
    ident, when = str(uuid.uuid4()), now()
    async with websockets.connect(url, ssl=ctx, additional_headers=p.headers("live", ident, when)) as ws:
        for i in range(seconds * 2):
            ident, when, body = p.batch(scans(i) if scan else [flow(now(), R.choice(APPS)[0]) for _ in range(R.randrange(1, 4))], purpose="live")
            head = json.dumps({"id": ident, "time": when, "sig": p.sign("live", ident, when, body)}).encode()
            await ws.send(struct.pack(">H", len(head)) + head + body)
            a = json.loads(await ws.recv())
            assert a["id"] == ident and not a["refused"], a
            await asyncio.sleep(0.5)


def scans(i: int) -> list[dict]:
    place = {"lat": 12.9352, "lon": 77.6245}
    sats = [{"system": s, "svid": n, "cn0": 20 + (n * 7 + i) % 25, "az": (n * 47 + i) % 360, "el": 10 + n * 11 % 75, "used": n % 3 != 0} for s in ("GPS", "Galileo") for n in range(1, 9)]
    nets = [{"ssid": f"Live {n}", "bssid": f"02:aa:00:00:00:{n:02x}", "channel": [1, 6, 11, 44][n % 4], "dbm": -45 - n * 2 + i % 3, "security": "WPA2"} for n in range(12)]
    cells = [{"radio": "LTE", "mcc": 404, "mnc": 45, "tac": 1201, "cid": 999_000 + n, "dbm": -90 - n * 5, "operator": "Sample Mobile"} for n in range(3)]
    return [{"kind": "scan", "tool": t, "at": now(), "place": place, "body": b} for t, b in (("sat", {"sats": sats}), ("wifi", {"networks": nets}), ("cell", {"cells": cells}))]


def connection(n: int):
    """One made-up connection: what its packets hold, in order, as (flow, bytes)."""
    pkg = R.choice(APPS)[0]
    host, tracker = R.choice(HOSTS[pkg])
    server, port, plain = f"203.0.113.{R.randrange(1, 250)}", 40_000 + n % 20_000, n % 5 == 0
    f = {"n": n, "id": uuid7(), "app": pkg, "host": None, "ip": server, "tracker": tracker, "port": 80 if plain else 443}
    at = [1, 1]
    def move(out: bool, flags: str, data: bytes = b""):
        ends = (PHONE, port, server, f["port"]) if out else (server, f["port"], PHONE, port)
        p = tcp(*ends, flags, data, seq=at[not out], ack=at[out])
        at[not out] += len(data) + ("S" in flags or "F" in flags)
        return p
    yield f
    yield udp(PHONE, port, "9.9.9.9", 53, question(host))
    yield move(True, "S")
    yield move(False, "SA")
    yield move(True, "A")
    f["host"] = host
    if plain:
        yield move(True, "PA", f"GET /v1/status?item={n} HTTP/1.1\r\nHost: {host}\r\nAccept: */*\r\n\r\n".encode())
        yield move(False, "PA", b'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n\r\n{"ok":true}')
    else:
        yield move(True, "PA", hello(1, host))
        yield move(False, "PA", hello(2) + tls(20, b"\1") + tls(23, os.urandom(900)))
        for _ in range(R.randrange(2, 30)):
            yield move(True, "PA", tls(23, os.urandom(R.randrange(40, 600))))
            whole = tls(23, os.urandom(R.randrange(200, 6000)))
            for i in range(0, len(whole), 1360):
                yield move(False, "PA", whole[i:i + 1360])
            yield move(True, "A")
    yield move(True, "FA")
    yield move(False, "FA")
    yield move(True, "A")


def packets(p: Phone, seconds: int):
    """Whole packets of several connections at once. Each one's flow record follows when it ends, as on the phone."""
    url, run, seq, count, n, open_, done = str(p.http.base_url), str(uuid.uuid4()), 0, 0, 0, [], []
    with Stream(p, ssl=ssl.create_default_context(cafile=os.environ.get("BC_CA")) if url.startswith("https") else None) as s:
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            while len(open_) < 6:
                n += 1
                c = connection(n)
                open_.append((next(c), c, []))
            out, seq, t = [], seq + 1, us() - 250_000
            named = {}
            for f, c, sizes in open_:
                for data in [x for _, x in zip(range(R.randrange(1, 9)), c, strict=False)]:
                    t += R.randrange(200, 9000)
                    out.append((f["n"], t, data))
                    sizes.append((t, len(data), data[12:16] == bytes(map(int, PHONE.split(".")))))
                if f.get("told", "") != f["host"]:  # once without its name, and again with it
                    f["told"] = f["host"]
                    named[f["n"]] = {k: f[k] for k in ("n", "id", "app", "host")}
                if c.gi_frame is None:
                    done.append((f, sizes))
            open_ = [x for x in open_ if x[1].gi_frame is not None]
            a = s.send(run, seq, out, flows=named.values(), lost=R.randrange(3, 40) if seq % 15 == 9 else 0)
            assert a["have"] == seq, a
            count += len(out)
            if done:
                r = p.send([rec("flow", {"app": f["app"], "version": "2.1.0", "host": f["host"], "ip": f["ip"], "port": f["port"], "proto": "tcp", "screen": True,
                                         "out": sum(z for _, z, o in sizes if o), "in": sum(z for _, z, o in sizes if not o), "ms": (sizes[-1][0] - sizes[0][0]) // 1000,
                                         **({} if f["port"] == 80 else {"tls": "1.3"}), **({"tracker": f["tracker"]} if f["tracker"] else {})}, sizes[0][0] // 1000) | {"id": f["id"]}
                            for f, sizes in done]).json()
                assert not r["refused"], r
                done = []
            time.sleep(0.25)
    print(count, "packets sent,", n - len(open_), "connections ended,", len(open_), "still open")


def main():
    cmd, *a = sys.argv[1:]
    if cmd == "pair":
        p = Phone(a[0], name=os.environ.get("PHONE_NAME", "Pixel 9"))
        digits = p.pair({"key": a[1], "code": a[2]})
        save(p)
        print(digits)
    elif cmd == "send":
        p = load()
        all_ = records(p)
        for i in range(0, len(all_), 400):
            r = p.send(all_[i:i + 400])
            r.raise_for_status()
            assert r.json()["refused"] == 0, [x for x in r.json()["records"] if x["is"] == "refused"][:3]
        bad = p.send([rec("flow", {"host": "no-app.example"}), rec("http", {"app": "com.bank.example", "host": "x", "method": "GET", "category": "bank"}) | {"sealed": "AAAA"}]).json()
        print(len(all_), "sent, refused on purpose:", bad["refused"])
    elif cmd == "approve":
        p = load()
        w = p.ask("approvals")
        n = int(a[0])
        assert n in w[0]["numbers"], w
        print(p.approve(w[0]["id"], n).status_code)
    elif cmd == "live":
        asyncio.run(live(load(), int(a[0])))
    elif cmd == "packets":
        packets(load(), int(a[0]))
    elif cmd == "scan":
        asyncio.run(live(load(), int(a[0]), scan=True))


if __name__ == "__main__":
    main()
