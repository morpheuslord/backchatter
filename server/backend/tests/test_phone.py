"""What phones send, and what the server makes of it."""

import json
import os
import struct
import uuid

import httpx
import pytest
import websockets.sync.client as ws

from .conftest import LAB, ORIGIN
from .phone import PART, Phone, now, rec, uuid7

APP = "com.example.idle"


def one(owner, ident):
    return owner.get(f"/api/records/{ident}").json()


def test_batch_is_stored_once(owner, phone):
    a = rec("flow", {"app": APP, "host": "Ads.Example.com", "port": 443, "out": 10, "in": 20, "tracker": "Ads", "screen": False, "version": "1.0"})
    bad = [rec("bluetooth.seen", {}), rec("flow", {}), {"id": "x"}, rec("flow", {"app": APP}, at=now() + 3_600_000)]
    b = phone.batch([a, *bad])
    send = lambda: phone.http.post("/ingest/v1/batches", content=b[2], headers=phone.headers("batch", b[0], b[1], b[2]))  # noqa: E731
    r = send().json()
    assert (r["stored"], r["refused"]) == (1, 4)
    assert "kind" in r["records"][1]["why"] and "ahead" in r["records"][4]["why"]
    assert send().json() == r  # the same batch again gives the same receipt
    assert phone.send([a]).json()["duplicate"] == 1  # the same record in another batch
    got = one(owner, a["id"])
    assert got["host"] == "ads.example.com" and got["device"] == phone.device
    assert owner.get("/api/devices").json()[0]["refusals"]


def test_wrong_keys_are_turned_away(phone, services):
    a = rec("flow", {"app": APP})
    ident, when, body = phone.batch([a])
    h = phone.headers("batch", ident, when, body)
    post = lambda c, hh: phone.http.post("/ingest/v1/batches", content=c, headers=hh).status_code  # noqa: E731
    assert post(body + b"x", h) == 401
    assert post(body, {**h, "X-BC-Id": str(uuid.uuid4())}) == 401
    assert post(body, phone.headers("live", ident, when, body)) == 401
    assert post(body, {}) == 401
    stranger = Phone(services["ingest"], headers=LAB)
    stranger.device, stranger.server = phone.device, phone.server
    assert stranger.send([a]).status_code == 401
    junk = os.urandom(200)
    assert post(junk, phone.headers("batch", ident, when, junk)) == 400


def test_pairing_code_works_once(owner, services):
    qr = owner.post("/api/devices/code").json()
    p = Phone(services["ingest"], "Spare", headers=LAB)
    p.pair(qr)
    try:
        Phone(services["ingest"], "Thief", headers=LAB).pair(qr)
        raise AssertionError("the code worked twice")
    except httpx.HTTPStatusError as e:
        assert e.response.status_code == 403
    assert owner.request("DELETE", f"/api/devices/{p.device}").status_code == 200
    assert p.send([]).status_code == 401


def test_cleaning_on_arrival(owner, phone):
    a = rec("http", {"app": APP, "host": "api.example.com", "method": "GET", "status": 200,
                     "path": "/me?token=abcdef123&mail=ana@example.com&page=2", "note": "card 4111 1111 1111 1111, +44 7700 900123",
                     "headers": {"Authorization": "Bearer abcdefghijkl", "Accept": "*/*"}})
    b = rec("event", {"title": "ana@example.com from aa:bb:cc:dd:ee:ff"})
    assert phone.send([a, b]).json()["stored"] == 2
    x, y = one(owner, a["id"])["body"], one(owner, b["id"])["body"]
    assert x["path"].startswith("/me?token=[removed]&mail=[email ") and x["path"].endswith("&page=2")
    assert x["headers"] == {"Authorization": "[removed]", "Accept": "*/*"}
    assert "[card 1111]" in x["note"] and "[phone " in x["note"]
    assert y["title"].endswith("from [device]")
    assert x["path"].split("mail=")[1].split("&")[0] == y["title"].split(" from")[0]  # same address, same label


def test_every_app_is_accepted_but_contents_must_be_sealed(phone):
    r = phone.send([rec("http", {"app": "com.paypal.android.p2pmobile", "host": "x.com", "method": "GET", "category": "bank"}),
                    rec("http", {"app": "a.b", "host": "x.com", "method": "GET", "req": {"body": "hi"}})]).json()
    assert r["stored"] == 1 and r["refused"] == 1


def test_sealed_contents_open_only_when_unlocked(owner, phone):
    at = now()
    ident = uuid7(at)
    value = {"req": {"headers": {"Cookie": "sid=12345678"}, "body": "{\"adid\":\"77\"}"}, "res": {"headers": {}, "body": "mail ana@example.com"}}
    r = {"id": ident, "kind": "http", "v": 1, "at": at, "body": {"app": APP, "host": "api.example.com", "method": "POST", "path": "/x", "status": 200},
         "sealed": phone.contents_of(ident, at, value)}
    assert phone.send([r]).json()["stored"] == 1
    assert one(owner, ident)["locked"] and one(owner, ident)["contents"] is None
    assert owner.post("/api/auth/unlock", json={"key": "A" * 43}).status_code == 403
    assert owner.post("/api/auth/unlock", json={"key": owner.secrets["contents_key"]}).status_code == 200
    c = one(owner, ident)["contents"]
    assert c["req"]["headers"]["Cookie"] == "[removed]" and "77" in c["req"]["body"] and "[email" in c["res"]["body"]
    tunnel = owner.get(f"/api/records/{ident}", headers={"X-BC-Route": "tunnel"})
    assert tunnel.status_code == 200 and tunnel.json()["contents"] is None  # signed in, but contents stay closed by default
    assert owner.post("/api/auth/unlock", json={"key": owner.secrets["contents_key"]}, headers={"X-BC-Route": "tunnel"}).status_code == 403
    owner.post("/api/auth/lock")
    assert one(owner, ident)["locked"]


def test_newer_revision_wins(owner, phone):
    s = rec("session", {"name": "Overnight", "start": now()}, rev=1)
    assert phone.send([s]).json()["stored"] == 1
    assert phone.send([{**s, "rev": 3, "body": {**s["body"], "name": "Overnight, done", "end": now()}}]).json()["stored"] == 1
    assert phone.send([{**s, "rev": 2}]).json()["duplicate"] == 1
    assert one(owner, s["id"])["body"]["name"] == "Overnight, done"
    assert next(x for x in phone.ask("sessions") if x["session"] == s["id"])["state"] == "received"


def test_files_continue_after_a_break(owner, phone):
    data = os.urandom(PART + 1000)
    sha = phone.upload(data, only=[1])
    assert phone.last.json() == {"complete": False, "missing": [0]}
    phone.upload(data)
    assert phone.last.json()["complete"]
    assert owner.get(f"/api/files/{sha}").content == data
    when = now()
    wrong = phone.seal(b"other", f"part:{'0' * 64}:0", "x", when)
    r = phone.http.put(f"/ingest/v1/files/{'0' * 64}/0", params={"size": 5, "parts": 1}, content=wrong,
                       headers=phone.headers(f"part:{'0' * 64}:0", "x", when, wrong))
    assert r.status_code == 422


def test_files_come_from_anywhere_unless_the_owner_says_no(owner, phone):
    headers = dict(phone.http.headers)
    try:
        phone.http.headers["X-BC-Route"] = "tunnel"
        assert owner.get("/api/cleaning").json()["files_through_tunnel"] is True
        data = os.urandom(2000)
        sha = phone.upload(data)
        assert owner.get(f"/api/files/{sha}").content == data
        owner.put("/api/cleaning", json={"files_through_tunnel": False}).raise_for_status()
        assert owner.get("/api/cleaning").json()["files_through_tunnel"] is False
        with pytest.raises(httpx.HTTPStatusError, match="403"):
            phone.upload(os.urandom(2000))
        phone.http.headers["X-BC-Route"] = "lab"
        phone.upload(os.urandom(2000))
    finally:
        phone.http.headers = headers
        owner.put("/api/cleaning", json={"files_through_tunnel": True})


def test_live_copy(owner, phone, services):
    host = "live.example.com"
    a = rec("flow", {"app": APP, "host": host})
    with httpx.stream("GET", services["api"] + "/api/live", headers={**LAB, "Cookie": "; ".join(f"{k}={v}" for k, v in owner.cookies.items())}, timeout=20) as s:
        lines = s.iter_lines()
        assert json.loads(next(lines)[6:])["type"] == "hello"
        ident, when = str(uuid.uuid4()), now()
        h = {**LAB, **phone.headers("live", ident, when)}
        with ws.connect(services["ingest"].replace("http", "ws") + "/ingest/v1/live", additional_headers=h) as c:
            i, t, body = phone.batch([a], purpose="live")
            head = json.dumps({"id": i, "time": t, "sig": phone.sign("live", i, t, body)}).encode()
            c.send(struct.pack(">H", len(head)) + head + body)
            assert json.loads(c.recv(timeout=10))["stored"] == 1
            seen = ""
            for line in lines:
                seen += line
                if host in seen:
                    break
            assert next(d for d in owner.get("/api/devices").json() if d["id"] == phone.device)["live"]


def test_tags_go_both_ways(owner, phone):
    import base64
    ndef = base64.b64encode(bytes.fromhex("d101085504652e636f6d2f61")).decode()
    made = owner.post("/api/tags", json={"name": "Door", "type": "url", "ndef": ndef}).json()["id"]
    assert next(t for t in phone.ask("tags") if t["id"] == made)["ndef"] == ndef
    t = rec("nfc.tag", {"name": "From phone", "type": "wifi", "ndef": ndef, "lock": False, "written": 1}, rev=1)
    assert phone.send([t]).json()["stored"] == 1
    assert next(x for x in owner.get("/api/tags").json() if x["id"] == t["id"])["ndef"] == ndef
    assert "ndef" not in one(owner, t["id"])["body"]  # the plain record does not hold it


def test_phone_approves_a_new_browser(owner, phone, services):
    new = httpx.Client(base_url=services["api"], headers={**LAB, "Origin": ORIGIN, "User-Agent": "Firefox/140 Windows"})
    assert new.get("/api/overview").status_code == 401
    for right in (False, True):
        o = new.post("/api/auth/login/begin").json()
        r = new.post("/api/auth/login/finish", json={"ticket": o["ticket"], "credential": owner.passkey.get(o["options"]), "days": 7}).json()
        assert r["signed_in"] is False
        a = next(x for x in phone.ask("approvals") if x["id"] == r["approval"])
        assert r["number"] in a["numbers"] and a["browser"] == "Firefox on Windows"
        assert new.get(f"/api/auth/approval/{r['approval']}").json()["state"] == "waiting"
        pick = r["number"] if right else next(n for n in a["numbers"] if n != r["number"])
        phone.approve(r["approval"], pick)
        assert new.get(f"/api/auth/approval/{r['approval']}").json()["state"] == ("approved" if right else "refused")
        assert new.get("/api/overview").status_code == (200 if right else 401)
    mine = next(b for b in new.get("/api/auth/access").json()["browsers"] if b["this"])
    assert owner.request("DELETE", f"/api/auth/browsers/{mine['id']}").status_code == 200
    assert new.get("/api/overview").status_code == 401
