"""This machine's bare address at home: https://192.168.x.x:3443 for browsers, http://192.168.x.x:3333 for phones only."""

import hashlib
import hmac
import json
import uuid
from datetime import UTC, datetime

import httpx
import pytest
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import x25519
from cryptography.hazmat.primitives.kdf.hkdf import HKDF

from backchatter.crypto import b64

from .conftest import LAB, ORIGIN
from .phone import Phone, now, rec

HOST = "192.168.1.5:3443"
PLAIN = {**LAB, "X-BC-Route": "home", "X-BC-Address": "192.168.1.30", "Host": HOST, "Origin": f"https://{HOST}", "User-Agent": "Mozilla/5.0 (X11; Linux) Firefox/140"}


@pytest.fixture
def web(services):
    return httpx.Client(base_url=services["api"], headers=PLAIN, timeout=60)


def route(services, **headers) -> str:
    return httpx.get(services["api"] + "/api/auth/state", headers={**PLAIN, **{k.replace("_", "-"): v for k, v in headers.items()}}).json()["route"]


def test_which_way_in(services):
    assert route(services) == "lan"
    assert route(services, Host="[fd00::5]:3443") == "lan"
    for other in ({"Host": "backchatter.example.com"}, {"Host": "evil.example:3333"}, {"Host": "8.8.8.8:3333"}, {"X_BC_Address": "8.8.8.8"},
                  {"Cf_Connecting_Ip": "203.0.113.9"}, {"Cf_Ray": "x"}, {"X_Proxy_Secret": "guess"}, {"X_BC_Route": "relayed"}):
        assert route(services, **other) == "tunnel", other
    # Without HTTPS the address is for phones. A browser gets nothing there, least of all a cookie.
    r = httpx.get(services["api"] + "/api/auth/state", headers={**PLAIN, "X-BC-Route": "front", "Host": "192.168.1.5:3333"})
    assert r.status_code == 403 and "3443" in r.json()["detail"]


def test_only_our_own_page_can_send(services):
    def ask(**h):
        return httpx.post(services["api"] + "/api/auth/phone", headers={**PLAIN, **h}, json={}).status_code

    for origin in ("http://192.168.1.5:3443", "https://192.168.1.5", "https://192.168.1.6:3443", "https://evil.example", "https://192.168.1.5:3443.evil.example", "null", ""):
        assert ask(Origin=origin) == 403, origin


def approve(web, phone, number=None, **body):
    a = web.post("/api/auth/phone", json=body).json()
    asked = next(x for x in phone.ask("approvals") if x["id"] == a["approval"])
    assert a["number"] in asked["numbers"] and asked["route"] == "lab"
    assert phone.approve(a["approval"], number or a["number"]).status_code == 200
    return a["approval"]


def test_the_phone_signs_a_browser_in(services, web, phone, owner):
    assert web.get("/api/records").status_code == 401
    ident = approve(web, phone, days=30)
    # Nobody else can collect it: not another device on the network, and not through the domain
    for thief in ({"X-BC-Address": "192.168.1.66"}, {"Host": "backchatter.example.com"}):
        r = httpx.get(f"{services['api']}/api/auth/approval/{ident}", headers={**PLAIN, **thief})
        assert r.json() == {"state": "expired"} and "set-cookie" not in r.headers
    r = web.get(f"/api/auth/approval/{ident}")
    assert r.json() == {"state": "approved"}
    cookie = r.headers["set-cookie"]
    assert cookie.startswith("bc-lan=") and "HttpOnly" in cookie and "SameSite=strict" in cookie and "Secure" not in cookie
    assert web.get("/api/records").status_code == 200

    # A session someone copied off the network opens nothing elsewhere
    value = web.cookies["bc-lan"]
    for name, headers in (("bc-lan", {"X-BC-Address": "192.168.1.66"}), ("bc", {"Host": "backchatter.example.com"}), ("bc-lan", {"Host": "backchatter.example.com"})):
        assert httpx.get(services["api"] + "/api/records", headers={**PLAIN, **headers, "Cookie": f"{name}={value}"}).status_code == 401
    assert httpx.get(services["api"] + "/api/records", headers={**PLAIN, "Cookie": f"bc-lan={owner.cookies['bc']}"}).status_code == 401

    # Nothing that hands out secrets or lets someone new in, even right after the phone said yes
    for method, path, body in (("POST", "auth/passkeys/begin", None), ("POST", "auth/codes", None), ("POST", "auth/unlock", {"key": "x"}), ("POST", "devices/code", None),
                               ("PATCH", f"devices/{phone.device}", {"confirm": True}), ("PUT", "ai/providers/claude", {"key": "x"}), ("PUT", "auth/wrap", {"passkey": "x", "wrap": "x"})):
        r = web.request(method, f"/api/{path}", json=body)
        assert r.status_code == 403 and ORIGIN in r.json()["detail"], path
    assert web.post("/api/auth/logout", headers={"Origin": ORIGIN}).status_code == 403  # a page from elsewhere

    # Steps that matter ask the phone again once the sign-in is 5 minutes old
    from .conftest import inside
    inside("", "await db.run(\"UPDATE browsers SET proved=now() - interval '1 hour' WHERE lan IS NOT NULL\")")
    change = lambda: web.put("/api/auth/lan", json={"address": "http://192.168.1.5:3333/"}).status_code  # noqa: E731
    assert change() == 428
    web.get(f"/api/auth/approval/{approve(web, phone)}")
    assert change() == 200
    for wrong in ("example.com:3333", "8.8.8.8:3333", "192.168.1.5:x"):
        assert web.put("/api/auth/lan", json={"address": wrong}).status_code == 400
    assert phone.ask("server") == {"lan": "http://192.168.1.5:3333", "takes": ["scan", "ble", "packets", "wifi.link"]}
    assert json.loads(owner.post("/api/devices/code").json()["qr"])["lan"] == "http://192.168.1.5:3333"
    assert web.post("/api/auth/logout").status_code == 200
    assert web.get("/api/records").status_code == 401


def test_a_wrong_number_lets_nobody_in(web, phone):
    ident = approve(web, phone, number=1)
    assert web.get(f"/api/auth/approval/{ident}").json() == {"state": "refused"}
    assert web.get("/api/records").status_code == 401


def test_setup_needs_the_domain(web, owner):
    assert web.post("/api/auth/setup/begin", json={"code": "0"}).status_code == 403


def test_someone_posing_as_cloudflare_shows_in_the_log(monkeypatch):
    from types import SimpleNamespace

    from backchatter import config, net
    monkeypatch.setattr(config, "PROXY_SECRET", LAB["X-Proxy-Secret"])
    c = SimpleNamespace(headers={"x-proxy-secret": LAB["X-Proxy-Secret"], "x-bc-route": "front", "x-bc-address": "192.168.1.66", "cf-connecting-ip": "203.0.113.9", "host": "x"}, client=None)
    assert net.address_of(c) == "203.0.113.9 via 192.168.1.66" and net.visitor(c) == "203.0.113.9" and net.route_of(c) == "tunnel"


def proof(phone, purpose, ident, when, status, body) -> str:
    """What the app works out to know that its own server answered."""
    shared = phone.seal_key.exchange(x25519.X25519PublicKey.from_public_bytes(phone.server))
    key = HKDF(hashes.SHA256(), 32, None, f"backchatter/1 answer {phone.device}".encode()).derive(shared)
    return b64(hmac.digest(key, f"backchatter/1 answer {purpose} {phone.device} {ident} {when} {status} {hashlib.sha256(body).hexdigest()}".encode(), "sha256"))


def test_the_phone_delivers_over_the_lan_and_knows_who_answered(services, phone, owner):
    at_home = Phone(services["ingest"], headers={k: v for k, v in PLAIN.items() if k != "Origin"} | {"X-BC-Route": "front", "Host": "192.168.1.5:3333"})
    at_home.__dict__.update({k: v for k, v in phone.__dict__.items() if k != "http"})
    ident, when, body = at_home.batch([rec("event", {"title": "At home"})])
    for _ in range(2):
        r = at_home.http.post("/ingest/v1/batches", content=body, headers=at_home.headers("batch", ident, when, body))
        assert r.json()["stored"] == 1 and r.headers["x-bc-answer"] == proof(at_home, "batch", ident, when, 200, r.content)
    assert next(d for d in owner.get("/api/devices").json() if d["id"] == phone.device)["last_route"] == "lan"
    sha, t = "a" * 64, now()
    r = at_home.http.put(f"/ingest/v1/files/{sha}/0", params={"size": 5, "parts": 9}, content=b"junk", headers=at_home.headers(f"part:{sha}:0", "x", t, b"junk"))
    assert r.status_code >= 400 and r.headers["x-bc-answer"] == proof(at_home, f"part:{sha}:0", "x", t, r.status_code, r.content)
    assert "x-bc-answer" not in at_home.http.get("/ingest/v1/sessions").headers


def test_live_answers_can_be_proved(services, phone):
    from websockets.sync.client import connect
    t = now()
    with connect(services["ingest"].replace("http", "ws") + "/ingest/v1/live", additional_headers={**LAB, **phone.headers("live", "x", t), "X-BC-Mac": "1"}) as ws:
        ident, when, body = phone.batch([rec("event", {"title": "Live"})], purpose="live", ident=str(uuid.uuid4()))
        head = json.dumps({"id": ident, "time": when, "sig": phone.sign("live", ident, when, body)}).encode()
        ws.send(len(head).to_bytes(2, "big") + head + body)
        mac, _, text = ws.recv().partition(".")
        assert json.loads(text)["stored"] == 1 and mac == proof(phone, "live", ident, when, 200, text.encode())


def test_secrets_stay_off_the_lan(services, web, phone, owner):
    assert web.post("/api/auth/recover", json={"code": "x"}).status_code == 403
    assert httpx.post(services["ingest"] + "/ingest/v1/pair", headers=PLAIN, json={"code": "x"}).status_code == 403
    web.get(f"/api/auth/approval/{approve(web, phone)}")
    for path in ("devices/x", "auth/passkeys/x"):
        assert web.delete(f"/api/{path}").status_code == 403, path


def test_the_lan_cannot_flood_the_phone(services, web, phone, owner):
    before = len(phone.ask("approvals"))

    def ask(n):
        return httpx.post(services["api"] + "/api/auth/phone", headers={**PLAIN, "X-BC-Address": f"192.168.1.{n}"}, json={}).status_code

    assert [ask(n) for n in (101, 101, 102, 103)] == [200] * 4
    assert ask(104) == 429 and ask(103) == 200
    assert len(phone.ask("approvals")) == before + 3
    for a in phone.ask("approvals"):
        phone.approve(a["id"], a["numbers"][0])
    assert ask(104) == 200


def test_running_scans_are_shown_and_not_stored(services, owner, phone):
    from websockets.sync.client import connect
    t = now()
    lines = [{"kind": "scan", "tool": tool, "at": at, "place": {"lat": 1, "lon": 2}, "body": {"sats": [{"svid": 7}]}}
             for tool, at in (("sat", t), ("bluetooth", t), ("wifi", t - 120_000))]
    import threading
    got = []

    def watch():
        with owner.stream("GET", "/api/live") as r:
            for x in r.iter_lines():
                if x.startswith("data: "):
                    got.append(json.loads(x[6:]))
                    if got[-1]["type"] == "scan":
                        return

    w = threading.Thread(target=watch, daemon=True)
    w.start()
    with connect(services["ingest"].replace("http", "ws") + "/ingest/v1/live", additional_headers={**LAB, **phone.headers("live", str(uuid.uuid4()), t)}) as ws:
        for _ in range(3):
            ident, when, body = phone.batch(lines, purpose="live")
            head = json.dumps({"id": ident, "time": when, "sig": phone.sign("live", ident, when, body)}).encode()
            ws.send(len(head).to_bytes(2, "big") + head + body)
            assert json.loads(ws.recv()) == {"id": ident, "stored": 0, "duplicate": 0, "refused": []}
            w.join(1)
    scan = got[-1]
    assert scan["type"] == "scan" and scan["tool"] == "sat" and scan["body"] == {"sats": [{"svid": 7}]}


def test_numbers_no_page_can_read_are_refused(phone):
    from backchatter import records
    for bad in ("1" + "0" * 400, "NaN", "Infinity", "-Infinity", "1e999"):
        with pytest.raises(ValueError):
            records.read(f'{{"kind":"scan","at":{bad}}}'.encode())
    for field in ("rev", "v"):
        row = {"id": str(uuid.uuid4()), "kind": "event", "at": now(), "body": {}, field: 2**40}
        with pytest.raises(records.Refused):
            records.check(row, "x")
    r = phone.send([{"id": str(uuid.uuid4()), "kind": "event", "at": float("nan"), "body": {"name": "x"}}])
    assert r.json()["refused"] == 1


def test_numbers_that_pages_add_up(phone, owner):
    flow = lambda **b: {"id": str(uuid.uuid4()), "kind": "flow", "at": now(), "body": {"app": "com.odd", "host": "odd.example", "link": "mobile", **b}}  # noqa: E731
    wifi = lambda v: {"id": str(uuid.uuid4()), "kind": "wifi.seen", "at": now(), "body": {"ssid": "odd", "bssid": "02:00:00:00:0d:0d", "security": "WPA2", "dbm": v, "channel": "6"}}  # noqa: E731
    sent = [flow(out=2**52, **{"in": "9" * 15}), flow(out=2**52, ms=-5), flow(out=[1], ms=True), flow(out=10.6),
            wifi("9" * 400), wifi(-60.4), wifi("-61"), wifi(10**9), wifi({}), wifi(None)]
    r = phone.send([*sent, flow(out=1.7e308), flow(ms=-1.7e308)]).json()
    assert [x["is"] for x in r["records"]] == ["stored"] * 10 + ["refused"] * 2
    body = [owner.get(f"/api/records/{x['id']}").json()["body"] for x in sent]
    assert [b.get("out") for b in body[:4]] == [2**52, 2**52, None, 11] and "ms" not in body[1] and "ms" not in body[2]
    assert [b.get("dbm") for b in body[4:]] == [None, -60, -61, None, None, None] and body[4]["channel"] == 6
    for page in ("wifi", "wifi/links", "apps", "apps/com.odd", "overview", "towers"):
        assert owner.get(f"/api/{page}").status_code == 200, page


def test_odd_questions_are_refused(owner):
    for page in ("records?device=%00", "records?q=a%00", "wifi/links?zone=%00", "track/wifi/%00", "wifi/links/%00", "wifi?device=%00"):
        assert owner.get(f"/api/{page}").status_code in (400, 404, 422), page
    day = next((x["key"] for x in owner.get("/api/wifi/links").json()["links"] if "mobile" in x["key"]), None)
    if day:
        assert owner.get(f"/api/wifi/links/{day.replace(str(datetime.now(UTC).date()), '9999-12-31')}").status_code in (400, 404)


def test_one_odd_record_never_holds_up_the_others(phone, owner):
    import base64
    good = {"id": str(uuid.uuid4()), "kind": "wifi.seen", "at": now(), "body": {"ssid": "a\x00b\ud800", "bssid": "02:00:00:00:00:01", "dbm": -50}}
    odd = [{"id": str(uuid.uuid4()), "kind": ["event"], "at": now(), "body": {}},
           {"id": str(uuid.uuid4()), "kind": "event", "at": now(), "body": {"name": "x"}, "labels": [{}]},
           {"id": str(uuid.uuid4()), "kind": "event", "at": now(), "body": {"name": "x"}, "files": 7},
           {"id": str(uuid.uuid4()), "kind": "nfc.tag", "at": now(), "body": {"name": "x", "ndef": base64.b64encode(b"x").decode(), "written": [1]}}]
    deep: dict = {}
    for _ in range(300):
        deep = {"a": deep}
    odd.append({"id": str(uuid.uuid4()), "kind": "event", "at": now(), "body": deep})
    r = phone.send([odd[0], good, *odd[1:]])
    assert r.status_code == 200, r.text
    assert [x["is"] for x in r.json()["records"]] == ["refused", "stored", *["refused"] * 4]
    assert owner.get(f"/api/records/{good['id']}").json()["body"]["ssid"] == "a\ufffdb\ufffd"


def test_streets(services, owner):
    assert httpx.get(services["api"] + "/api/map/0/0/0", headers=LAB).status_code == 401
    assert owner.get("/api/map/3/8/0").status_code == 404
    r = owner.get("/api/map/3/1/1")  # without a way out the page is told why
    assert r.status_code == 200 or r.status_code == 503 and r.json()["detail"]
