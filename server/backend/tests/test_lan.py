"""The plain LAN address, http://192.168.x.x:3333, next to the domain on the same port."""

import hashlib
import hmac
import json
import uuid

import httpx
import pytest
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import x25519
from cryptography.hazmat.primitives.kdf.hkdf import HKDF

from backchatter.crypto import b64

from .conftest import LAB, ORIGIN
from .phone import Phone, now, rec

HOST = "192.168.1.5:3333"
PLAIN = {**LAB, "X-BC-Route": "front", "X-BC-Address": "192.168.1.30", "Host": HOST, "Origin": f"http://{HOST}", "User-Agent": "Mozilla/5.0 (X11; Linux) Firefox/140"}


@pytest.fixture
def web(services):
    return httpx.Client(base_url=services["api"], headers=PLAIN, timeout=60)


def route(services, **headers) -> str:
    return httpx.get(services["api"] + "/api/auth/state", headers={**PLAIN, **{k.replace("_", "-"): v for k, v in headers.items()}}).json()["route"]


def test_which_way_in(services):
    assert route(services) == "lan"
    assert route(services, Host="[fd00::5]:3333") == "lan"
    for other in ({"Host": "backchatter.example.com"}, {"Host": "evil.example:3333"}, {"Host": "8.8.8.8:3333"}, {"X_BC_Address": "8.8.8.8"},
                  {"Cf_Connecting_Ip": "203.0.113.9"}, {"Cf_Ray": "x"}, {"X_Proxy_Secret": "guess"}):
        assert route(services, **other) == "tunnel", other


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
    assert phone.ask("server") == {"lan": f"http://{HOST}"}
    assert json.loads(owner.post("/api/devices/code").json()["qr"])["lan"] == f"http://{HOST}"
    assert web.post("/api/auth/logout").status_code == 200
    assert web.get("/api/records").status_code == 401


def test_a_wrong_number_lets_nobody_in(web, phone):
    ident = approve(web, phone, number=1)
    assert web.get(f"/api/auth/approval/{ident}").json() == {"state": "refused"}
    assert web.get("/api/records").status_code == 401


def test_recovery_code_works_at_home_and_setup_does_not(web, owner):
    assert web.post("/api/auth/setup/begin", json={"code": "0"}).status_code == 403
    assert web.post("/api/auth/recover", json={"code": owner.secrets["codes"][-1]}).status_code == 200
    assert web.get("/api/records").status_code == 200
    assert web.post("/api/auth/passkeys/begin").status_code == 403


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
    at_home = Phone(services["ingest"], headers={k: v for k, v in PLAIN.items() if k != "Origin"})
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
