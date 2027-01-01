"""The interface's side: every page's data, investigations, exports, decoding, cleaning and backups."""

import base64
import io
import json
import struct
import subprocess
import sys
import zipfile
from datetime import UTC, datetime, timedelta

import numpy as np
import pytest

from .conftest import inside
from .phone import now, rec

DAY = 86_400_000
HOUR = 3_600_000


def pcap(link: int, frames: list[bytes]) -> bytes:
    out = struct.pack("<IHHiIII", 0xA1B2C3D4, 2, 4, 0, 0, 65535, link)
    for i, f in enumerate(frames):
        out += struct.pack("<IIII", 1_798_000_000 + i, 0, len(f), len(f)) + f
    return out


BEACON = (bytes.fromhex("80000000ffffffffffff021122334455021122334455" "1000") + bytes(8) + bytes.fromhex("64001104")
          + b"\x00\x07TestLab" + bytes.fromhex("010882848b968c129824" "030106") + bytes.fromhex("30140100000fac040100000fac040100000fac020000"))


def ook(bits: str, rate=250_000, repeat=4) -> bytes:
    """A remote control that sends short and long pulses."""
    a = [np.zeros(2000)]
    for _ in range(repeat):
        for b in bits:
            on = int(rate * (900e-6 if b == "1" else 300e-6))
            a += [np.ones(on), np.zeros(int(rate * 1200e-6) - on)]
        a.append(np.zeros(int(rate * 10e-3)))
    x = np.concatenate(a)
    rng = np.random.default_rng(1)
    iq = np.stack([x * 90, np.zeros_like(x)], 1) + 127.5 + rng.normal(0, 3, (len(x), 2))
    return np.clip(iq, 0, 255).astype(np.uint8).tobytes()


@pytest.fixture(scope="module")
def data(owner, phone):
    """Two days of a small life."""
    t, place = now() - 2 * HOUR, {"lat": 52.52, "lon": 13.405}
    d = {"flow": rec("flow", {"app": "com.shop", "version": "2.0", "host": "t.tracker.io", "out": 900, "in": 100, "tracker": "Analytics", "screen": False}, t),
         "old": rec("flow", {"app": "com.shop", "version": "1.0", "host": "api.shop.com", "out": 50, "in": 70}, t - DAY),
         "http": rec("http", {"app": "com.shop", "host": "api.shop.com", "method": "GET", "path": "/v1/cart?id=7", "status": 200, "ms": 20, "out": 1, "in": 2}, t),
         "app": rec("app", {"pkg": "com.shop", "name": "Shop", "version": "2.0", "trackers": ["Analytics"]}, t),
         "change": rec("app.change", {"pkg": "com.shop", "what": "updated", "from": "1.0", "to": "2.0", "version": "2.0"}, t),
         "browse": rec("flow", {"app": "com.android.chrome", "host": "www.news.co.uk", "browser": True}, t),
         "browse2": rec("flow", {"app": "com.android.chrome", "host": "ads.net", "browser": True, "tracker": "Ads"}, t + 1000),
         "open": rec("app.use", {"app": "com.shop", "action": "opened"}, t), "close": rec("app.use", {"app": "com.shop", "action": "closed"}, t + 60_000),
         "tower": rec("tower.seen", {"radio": "LTE", "mcc": 262, "mnc": 1, "tac": 5, "cid": 77, "dbm": -80, "operator": "Telekom"}, t, place=place),
         "wifi": rec("wifi.seen", {"ssid": "TestLab", "bssid": "02:11:22:33:44:55", "channel": 6, "dbm": -50, "security": "WPA2"}, t, place=place),
         "sat": rec("sat.seen", {"sats": [{"system": "GPS", "svid": 5, "cn0": 40, "az": 10, "el": 60, "used": True}]}, t, place=place),
         "alert": rec("tower.alert", {"title": "Dropped to 2G", "detail": "For 3 minutes"}, t),
         "nfc": rec("nfc.read", {"type": "NTAG215", "uid": "04a1", "ndef": "0QEIVQRlLmNvbS9h"}, t),
         "finding": rec("finding", {"title": "Sends the ad id", "severity": "leak", "area": "PRIVACY", "app": "com.shop"}, t)}
    bits = "101100111000111100001010"
    for name, form, blob in (("wifi_pcap", "pcap", pcap(105, [BEACON])), ("ook", "cu8", ook(bits)), ("tag", "ndef", bytes.fromhex("d101085504652e636f6d2f61"))):
        sha = phone.upload(blob)
        d[name] = rec("capture", {"name": name, "format": form, "rate": 250_000, "source": "board"}, t, files=[f"sha256:{sha}"])
        d[name]["sha"] = sha
    d["bits"] = bits
    r = phone.send([x for x in d.values() if isinstance(x, dict)]).json()
    assert r["refused"] == 0, r
    return d


def test_every_page_answers(owner, phone, data):
    day = datetime.fromtimestamp(data["flow"]["at"] / 1000, UTC).replace(hour=0, minute=0, second=0, microsecond=0).isoformat().replace("+00:00", "Z")
    for dev in ("", phone.device):
        for path in ("overview", "records", "apps", "towers", "wifi", "sessions", "findings", "collections", "devices", "cleaning", "tags", "satellites",
                     "radio", "radio/decoders", "history/sites", "history/apps", "ai/providers", "ai/runs", "auth/access", "auth/state", f"timeline?day={day}"):
            r = owner.get(f"/api/{path}", params={"device": dev} if dev and "?" not in path else None)
            assert r.status_code == 200, (path, r.text)
    o = owner.get("/api/overview").json()
    assert any(n["title"] == "Dropped to 2G" for n in o["needs"])


def test_apps_servers_and_search(owner, data):
    a = next(x for x in owner.get("/api/apps").json() if x["pkg"] == "com.shop")
    assert a["name"] == "Shop" and a["connections"] == 2 and a["screen_off"] == 1
    assert owner.get("/api/apps/com.shop").json()["versions"] == ["1.0", "2.0"]
    assert owner.get("/api/servers/api.shop.com").json()["endpoints"][0]["path"] == "/v1/cart"
    assert {x["page"] for x in owner.get("/api/search", params={"q": "shop"}).json()} >= {"apps", "traffic"}
    c = owner.get("/api/compare", params={"by": "version", "left": "1.0", "right": "2.0", "app": "com.shop"}).json()
    assert {(r["host"], "left" in r, "right" in r) for r in c["rows"]} == {("api.shop.com", True, False), ("t.tracker.io", False, True)}


def test_paging_covers_everything_once(owner, data):
    seen, before = [], None
    while True:
        r = owner.get("/api/records", params={"limit": 7, **({"before": before} if before else {})}).json()
        seen += [x["id"] for x in r["records"]]
        before = r["next"]
        if not before:
            break
    assert len(seen) == len(set(seen)) >= 15


def test_history(owner, data):
    h = owner.get("/api/history/sites").json()
    assert h["visits"][0]["site"] == "news.co.uk" and h["with"]["news.co.uk"][0][0] == "ads.net"
    a = owner.get("/api/history/apps").json()[0]
    assert a["name"] == "Shop" and a["until"]


def test_maps(owner, data):
    t = owner.get("/api/towers").json()
    c = next(x for x in t["cells"] if x["cid"] == "77")
    assert c["place"] == {"places": 1, "phones": 1, "rounded": False, "placed": False} and not c["known"]  # one spot tells no place
    assert "TestLab" in [x["ssid"] for x in owner.get("/api/wifi").json()["networks"]]


def test_wifi_recording_is_translated_and_edited(owner, data):
    s = owner.get(f"/api/radio/files/{data['wifi_pcap']['sha']}").json()
    assert s["total"] == 1 and s["frames"][0]["from"] == "02:11:22:33:44:55", s
    f = {x["name"]: x for x in owner.get(f"/api/radio/files/{s['sha']}/frames/0").json()["fields"]}
    assert f["Name"]["value"] == "TestLab"
    new = owner.post(f"/api/radio/files/{s['sha']}/edit", json={"frame": 0, "field": "Name", "value": "Changed name"}).json()["sha"]
    g = {x["name"]: x for x in owner.get(f"/api/radio/files/{new}/frames/0").json()["fields"]}
    assert g["Name"]["value"] == "Changed name" and {k: v["value"] for k, v in g.items() if k != "Name"} == {k: v["value"] for k, v in f.items() if k != "Name"}
    assert owner.get(f"/api/radio/files/{new}").json()["parent"] == s["sha"]
    assert owner.get(f"/api/files/{s['sha']}").content == pcap(105, [BEACON])  # the original stays
    assert owner.post(f"/api/radio/files/{s['sha']}/edit", json={"frame": 0, "field": "Name", "value": "x" * 40}).status_code == 422
    assert "02:11:22:33:44:55" in owner.get(f"/api/radio/files/{s['sha']}/csv").text


def test_remote_control_is_read(owner, data):
    url = f"/api/radio/files/{data['ook']['sha']}"
    m = owner.get(url).json()["messages"][0]
    assert m["bits"] == data["bits"] and m["times"] == 4
    d = {"name": "Gate", "bits": 24, "fields": [{"name": "Key", "start": 0, "length": 8, "equals": "179"}, {"name": "Temp", "start": 8, "length": 8, "times": 0.1, "unit": "C"}]}
    ident = owner.post("/api/radio/decoders", json=d).json()["id"]
    fit = owner.get(url).json()["messages"][0]["fits"][0]
    assert fit["name"] == "Gate" and fit["values"][1]["value"] == 14.3
    owner.request("DELETE", f"/api/radio/decoders/{ident}")


def test_broken_recordings_do_no_harm(owner, phone):
    for form, blob in (("pcap", b"\xd4\xc3\xb2\xa1" + b"\xff" * 60), ("ndef", b"\xff" * 30), ("cu8", b"\x01"), ("zip", b"PK")):
        sha = phone.upload(blob)
        phone.send([rec("capture", {"name": "broken", "format": form}, files=[sha])])
        r = owner.get(f"/api/radio/files/{sha}")
        assert r.status_code == 200 and (r.json().get("error") or not r.json().get("messages")), (form, r.text)


def test_collection_and_its_exports(owner, data, tmp_path):
    c = owner.post("/api/collections", json={"name": "Shop review", "why": "Check é", "scope": {"App": "Shop"}}).json()["id"]
    for k in ("http", "wifi_pcap"):
        assert owner.post(f"/api/collections/{c}/items", json={"ref_kind": "record", "ref": data[k]["id"], "title": k}).status_code == 200
    owner.post(f"/api/collections/{c}/items", json={"ref_kind": "app", "ref": "com.shop", "title": "Shop"})
    w = owner.get(f"/api/collections/{c}").json()
    assert w["findings"][0]["title"] == "Sends the ad id" and len(w["items"]) == 3
    assert owner.request("DELETE", f"/api/records/{data['http']['id']}").status_code == 409  # evidence
    assert owner.get(f"/api/collections/{c}/export?format=pdf").content[:5] == b"%PDF-"
    assert owner.get(f"/api/collections/{c}/export?format=sarif").json()["runs"][0]["results"][0]["level"] == "warning"
    z = zipfile.ZipFile(io.BytesIO(owner.get(f"/api/collections/{c}/export?format=zip").content))
    z.extractall(tmp_path)
    subprocess.run(["sha256sum", "-c", "SHA256SUMS"], cwd=tmp_path, check=True, capture_output=True)
    subprocess.run(["openssl", "pkeyutl", "-verify", "-pubin", "-inkey", "signing-key.pem", "-rawin", "-in", "SHA256SUMS", "-sigfile", "SHA256SUMS.sig"],
                   cwd=tmp_path, check=True, capture_output=True)
    assert json.loads((tmp_path / "requests.har").read_text())["log"]["entries"][0]["request"]["url"].startswith("https://api.shop.com/v1/cart")


def test_other_sites_cannot_act(owner):
    assert owner.post("/api/auth/codes", headers={"Origin": "https://evil.example"}).status_code == 403


def test_old_session_secret_ends_the_browser(owner, services, env):
    import httpx
    import psycopg
    from .conftest import LAB, ORIGIN
    w = httpx.Client(base_url=services["api"], headers={**LAB, "Origin": ORIGIN})
    assert w.post("/api/auth/recover", json={"code": owner.secrets["codes"][0]}).status_code == 200
    assert w.post("/api/auth/recover", json={"code": owner.secrets["codes"][0]}).status_code == 403
    stolen = dict(w.cookies)
    with psycopg.connect(env["DATABASE_URL"]) as c:
        ident = c.execute("SELECT id FROM browsers ORDER BY at DESC LIMIT 1").fetchone()[0]
    assert str(ident) not in str(stolen)  # the cookie says nothing readable
    plain = f"{ident}.{'x' * 43}"
    for made_up in (plain, base64.urlsafe_b64encode(plain.encode()).decode(), "", "é", "A" * 200):
        assert httpx.get(services["api"] + "/api/auth/ok", headers={**LAB, "Cookie": f"{next(iter(stolen))}={made_up}".encode()}).status_code == 401

    def age(column, minutes):
        with psycopg.connect(env["DATABASE_URL"]) as c:
            c.execute(f"UPDATE browsers SET {column}=now()-make_interval(mins=>%s) WHERE id=%s", (minutes, ident))

    age("rotated", 11)
    assert w.get("/api/tags/reader/nonsense").status_code == 422  # a refusal still carries the new secret
    assert dict(w.cookies) != stolen
    lost = dict(w.cookies)  # this answer arrived, but the next one gets lost on the way
    assert w.get("/api/auth/ok").status_code == 200
    age("rotated", 11)
    assert httpx.get(services["api"] + "/api/auth/ok", headers=LAB, cookies=lost).status_code == 200
    age("rotated", 2)
    assert w.get("/api/auth/ok").status_code == 200 and dict(w.cookies) != lost
    assert w.get("/api/auth/ok").status_code == 200
    age("confirmed", 2)
    assert httpx.get(services["api"] + "/api/auth/access", headers=LAB, cookies=stolen).status_code == 401
    assert w.get("/api/auth/ok").status_code == 200  # too old to matter
    assert httpx.get(services["api"] + "/api/auth/access", headers=LAB, cookies=lost).status_code == 401
    assert w.get("/api/auth/access").status_code == 401  # the one before was used again, so both are signed out


def test_sensitive_steps_ask_again(owner, env, data):
    import psycopg
    with psycopg.connect(env["DATABASE_URL"]) as c:
        c.execute("UPDATE browsers SET proved=now()-interval '6 minutes'")
    assert owner.post("/api/devices/code").status_code == 428
    o = owner.post("/api/auth/prove/begin").json()
    assert owner.post("/api/auth/prove/finish", json={"ticket": o["ticket"], "credential": owner.passkey.get(o["options"])}).status_code == 200
    assert owner.post("/api/devices/code").status_code == 200


def test_cleaning_keeps_evidence(owner, phone, data, env):
    old = now() - 400 * DAY
    a, b = (rec("http", {"app": "com.shop", "host": "old.example.com", "method": "GET", "path": "/"}, old) for _ in range(2))
    assert phone.send([a, b]).json()["stored"] == 2
    assert owner.patch(f"/api/records/{a['id']}", json={"evidence": True}).status_code == 200
    assert owner.put("/api/cleaning", json={"rules": {"round": True}, "keep": {"Decrypted requests": 365}}).status_code == 200

    text = ("OBJECT_NAME,OBJECT_ID,EPOCH,MEAN_MOTION,ECCENTRICITY,INCLINATION,RA_OF_ASC_NODE,ARG_OF_PERICENTER,MEAN_ANOMALY,EPHEMERIS_TYPE,"
            "CLASSIFICATION_TYPE,NORAD_CAT_ID,ELEMENT_SET_NO,REV_AT_EPOCH,BSTAR,MEAN_MOTION_DOT,MEAN_MOTION_DDOT\n"
            f"GPS BIIR-2  (PRN 13),1997-035A,{datetime.now(UTC) - timedelta(hours=5):%Y-%m-%dT%H:%M:%S.000000},2.00563,.0085,55.5,120.1,55.0,305.9,0,U,24876,999,20000,0,.00000012,0\n")
    inside("from backchatter import worker", "await worker.job('cleaning', worker.clean)", f"assert await worker.store_orbits('GPS', {text!r}) == 1")
    assert owner.get(f"/api/records/{a['id']}").status_code == 200
    assert owner.get(f"/api/records/{b['id']}").status_code == 404
    assert owner.get("/api/cleaning").json()["runs"][0]["deleted"] == {"Decrypted requests": 1}
    s = owner.get("/api/satellites").json()
    g = s["satellites"][0]
    assert g["prn"] == 13 and 19_000 < g["km"] < 21_500 and abs(g["lat"]) < 57 and "el" in g and len(g["path"]) == 25
    assert owner.get("/api/satellites/passes?norad=24876&lat=52.5&lon=13.4").json()


def test_cleaning_trial(owner):
    r = owner.post("/api/cleaning/try", json={"text": '{"password": 1234, "mail": "a@b.de", "ok": 3}'}).json()
    assert json.loads(r["text"])["password"] == "[removed]" and r["changed"] == 2


def test_usb_reader(owner, phone, env):
    """The web asks, the helper answers through Redis, and a read is kept once."""
    import redis

    q = redis.from_url(env["REDIS_URL"])
    assert owner.get("/api/tags/reader").json() is None
    assert owner.post("/api/tags/reader", json={"do": "read"}).status_code == 409
    q.set("nfc:reader", json.dumps({"name": "ACR122U"}), ex=30)
    assert owner.get("/api/tags/reader").json() == {"name": "ACR122U"}
    ident = owner.post("/api/tags/reader", json={"do": "read"}).json()["id"]
    assert owner.get(f"/api/tags/reader/{ident}").json()["state"] == "waiting"
    job = json.loads(q.lpop("nfc:jobs"))
    assert job["id"] == ident and job["do"] == "read"
    q.set(f"nfc:job:{ident}", json.dumps({"state": "done", "do": "read", "uid": "04:a1:b2", "chip": "NTAG215", "locked": False, "ndef": "0QEOVQR4LnNo", "size": 496}))
    first = owner.get(f"/api/tags/reader/{ident}").json()
    assert first["record"] and owner.get(f"/api/tags/reader/{ident}").json()["record"] == first["record"]
    kept = [r for r in owner.get("/api/records?kind=nfc.read").json()["records"] if r["body"].get("uid") == "04:a1:b2"]
    assert len(kept) == 1 and kept[0]["body"]["by"] == "USB reader"
    q.delete("nfc:reader")


def test_jobs_run_on_request(owner, env):
    import redis

    owner.post("/api/auth/prove/finish", json={})  # whatever its answer, an unknown job is refused
    assert owner.post("/api/jobs/everything").status_code in (404, 422, 428)
    o = owner.post("/api/auth/prove/begin").json()
    assert owner.post("/api/auth/prove/finish", json={"ticket": o["ticket"], "credential": owner.passkey.get(o["options"])}).status_code == 200
    assert owner.post("/api/jobs/cleaning").status_code == 200
    assert redis.from_url(env["REDIS_URL"]).get("run:cleaning") == b"1"


def test_decoder_is_sealed():
    """After reading its input, the decoder can open nothing: not the keys, not the network."""
    code = ("import socket\nfrom backchatter import decode\ndecode.seal()\n"
            "for f in (lambda: open('/etc/hostname'), socket.socket):\n    try:\n        f()\n        raise SystemExit('open')\n    except OSError:\n        pass\n")
    subprocess.run([sys.executable, "-c", code], check=True)


def test_hostile_text_is_cleaned_quickly():
    import time

    from backchatter.cleaning import Cleaner

    t = time.monotonic()
    Cleaner({}).text("eyJ-" * 64_000)
    Cleaner({}).text("a@" * 128_000)
    Cleaner({}).text("+1 " * 80_000)
    Cleaner({}).text("password" * 32_000)
    Cleaner({}).text("token_" * 40_000)
    assert time.monotonic() - t < 2


def test_cloudflare_access_is_checked(monkeypatch):
    import time
    from types import SimpleNamespace

    import jwt
    from cryptography.hazmat.primitives.asymmetric import rsa
    from fastapi import HTTPException

    from backchatter import auth, config

    ours, other = (rsa.generate_private_key(65537, 2048) for _ in range(2))
    monkeypatch.setattr(config, "CF_TEAM", "lab")
    monkeypatch.setattr(config, "CF_AUD", "this-app")
    monkeypatch.setattr(auth, "_jwks", SimpleNamespace(get_signing_key_from_jwt=lambda _: SimpleNamespace(key=ours.public_key())))

    def enter(key=ours, **claims):
        token = jwt.encode({"aud": "this-app", "iss": "https://lab.cloudflareaccess.com", "exp": time.time() + 60} | claims, key, "RS256")
        auth.through_tunnel(SimpleNamespace(headers={"cf-access-jwt-assertion": token}))

    enter()
    for bad in ({"key": other}, {"aud": "another-app"}, {"iss": "https://evil.cloudflareaccess.com"}, {"exp": time.time() - 60}):
        with pytest.raises(HTTPException):
            enter(**bad)
