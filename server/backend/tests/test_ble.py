"""Bluetooth goes after a day, and no path keeps it longer. NFC reads with their steps."""

import asyncio
import base64
import json
import os
import subprocess
import threading
import uuid
from datetime import UTC, datetime

import psycopg
import pytest

from .conftest import LAB, inside
from .phone import now, rec

MIN, HOUR, DAY = 60_000, 3_600_000, 86_400_000
B64 = lambda h: base64.b64encode(bytes.fromhex(h)).decode()  # noqa: E731
AIRTAG = "1eff4c001219" + "10" + "ab" * 24


def heard(address, raw="02011a", at=None, place=None, **body):
    return rec("ble.seen", {"address": address, "dbm": -60, "type": "Tag", "raw": B64(raw), **body}, at, place=place)


def sql(q, *a):
    with psycopg.connect(os.environ["DATABASE_URL"]) as c:
        r = c.execute(q, a)
        return r.fetchall() if r.description else r.rowcount


def find(owner, address, **q):
    return next((d for d in owner.get("/api/ble", params=q).json()["devices"] if d["address"] == address), None)


def test_a_device_and_what_changed(owner, phone):
    a, t = "AA:00:00:00:00:01", now()
    sent = [heard(a.lower(), AIRTAG, t - 3 * MIN, tag="AirTag", name="Keys", fields={"Status": "With its owner", "Battery": "Full"}, unknown=["Rotating key"]),
            heard(a, AIRTAG, t - 2 * MIN, tag="AirTag", fields={"Status": "With its owner", "Battery": "Full"}, unknown=["Rotating key"]),
            heard(a, AIRTAG[:-2] + "ff", t - MIN, tag="AirTag", dbm=-48, fields={"Status": "Away from its owner", "Battery": "Full"}, unknown=["Rotating key"])]
    assert phone.send(sent).json()["stored"] == 3
    assert phone.send(sent[:1]).json()["duplicate"] == 1
    d = find(owner, a)
    assert (d["n"], d["name"], d["tag"], d["own"], d["dbm"], d["best"], d["place"]) == (3, "Keys", "AirTag", False, -48, -48, None)
    assert find(owner, a, device=phone.device) and not find(owner, a, device="ph_other")
    one = owner.get(f"/api/ble/{d['id']}").json()
    assert one["address"] == a and [x["dbm"] for x in one["signal"]] == [-60, -60, -48]
    assert [x["body"]["fields"]["Status"] for x in one["changes"]] == ["Away from its owner", "With its owner"]
    assert one["changes"][0]["of"] == 2 and one["changes"][0]["body"]["unknown"] == ["Rotating key"]


def test_place_is_that_of_guess(owner, phone):
    from backchatter.place import NEAR, guess
    a, t = "AA:00:00:00:00:02", now()
    spots = [(51.4800 + i * 0.0003, -0.0100 + (i % 3) * 0.0006, -90 + i * 3) for i in range(9)]
    near = [(la + 0.00002, lo, v - 5) for la, lo, v in spots]  # the same squares, weaker
    phone.send([heard(a, at=t - i * 1000, place={"lat": la, "lon": lo}, dbm=v) for i, (la, lo, v) in enumerate(near + spots)]
               + [heard(a, at=t, place={"lat": 52, "lon": -0.6, "rounded_m": 1000}, dbm=-30)])
    p, g = find(owner, a)["place"], guess(spots + near, **NEAR)
    assert p["places"] == g["places"] and not p["rounded"]
    assert p["lat"] == pytest.approx(g["lat"]) and p["lon"] == pytest.approx(g["lon"]) and p["off"] == pytest.approx(g["off"])


def test_refused(owner, phone):
    before = sql("SELECT count(*) FROM refusals")[0][0]
    r = phone.send([heard("AA:00:00:00:00:03", at=now() - DAY - 1000), heard("AA:00:00:00:00:03", at=now() - DAY + MIN), heard(""), heard("AA:00:00:00:00:03", raw="", fields=[1]),
                    {**heard("AA:00:00:00:00:03"), "kind": "ble.other"}]).json()["records"]
    assert [x["is"] for x in r] == ["refused", "stored", "refused", "refused", "refused"]
    assert "1 day" in r[0]["why"] and set(r[0]) == {"id", "is", "why"}
    assert sql("SELECT count(*) FROM refusals")[0][0] == before + 3  # one that is only late is no news for the owner


def test_a_hostile_name_does_not_stop_the_batch(owner, phone):
    r = phone.send([heard("AA:00:00:00:00:04", name="a\0b\ud800", fields={"x\0": "\0"}), rec("nfc.read", {"type": "NTAG213", "uid": "04\0"})])
    assert r.json()["stored"] == 2
    assert find(owner, "AA:00:00:00:00:04")["name"] == "a\ufffdb\ufffd"


def test_no_path_keeps_it(owner, phone):
    a, mark = "AA:00:00:00:00:05", "zebrafish"
    r = heard(a, name=mark, company=mark, place={"lat": 1, "lon": 2})
    other = rec("event", {"title": "ordinary"})
    f = rec("finding", {"title": "Something", "evidence": [r["id"]]})
    assert phone.send([r, other, f]).json()["stored"] == 3
    i = r["id"]
    # records, evidence flag, deleting, timeline, search
    assert owner.get(f"/api/records/{i}").status_code == 404
    assert owner.patch(f"/api/records/{i}", json={"evidence": True}).status_code == 404
    assert owner.get("/api/records", params={"kind": "ble.seen"}).json()["records"] == []
    assert owner.get("/api/records", params={"q": mark}).json()["records"] == [] and owner.get("/api/search", params={"q": mark}).json() == []
    day = owner.get("/api/timeline", params={"day": datetime.now(UTC).strftime("%Y-%m-%dT00:00:00Z")}).text
    assert "ordinary" in day and mark not in day + owner.get("/api/overview").text
    # a finding's proof
    assert next(x for x in owner.get("/api/findings").json() if x["id"] == f["id"])["proof"] is None
    made = owner.post("/api/findings", json={"title": "Mine", "evidence": [i]}).json()["id"]
    assert next(x for x in owner.get("/api/findings").json() if x["id"] == made)["proof"] is None
    # a collection, also one that names it by hand, and its export
    c = owner.post("/api/collections", json={"name": "Case"}).json()["id"]
    assert owner.post(f"/api/collections/{c}/items", json={"ref_kind": "record", "ref": i, "title": "x"}).status_code == 404
    sql("INSERT INTO collection_items (collection,ref_kind,ref,title) VALUES (%s,'record',%s,'x')", c, i)
    assert owner.get(f"/api/collections/{c}").json()["items"][0]["gone"]
    z = owner.get(f"/api/collections/{c}/export", params={"format": "zip"})
    import io
    import zipfile
    with zipfile.ZipFile(io.BytesIO(z.content)) as b:
        assert not any(n.startswith("records/") for n in b.namelist()) and not any(mark.encode() in b.read(n) for n in b.namelist())
    # a pack for the AI, over everything and over that collection
    q, s = str(uuid.uuid4()), str(uuid.uuid4())
    sql("INSERT INTO ai_runs (id,question,source,provider,model) SELECT x::uuid,'q','{}','ollama','m' FROM unnest(%s::text[]) x", [q, s])
    inside("import uuid\nfrom backchatter.ai_api import build", f"await build(uuid.UUID('{q}'), {{'days': 7}})", f"await build(uuid.UUID('{s}'), {{'collection': uuid.UUID('{c}')}})")
    assert sql("SELECT count(*) FROM ai_pack WHERE run=%s", q)[0][0] > 0
    assert sql("SELECT count(*) FROM ai_pack WHERE run=ANY(%s) AND (kind='ble.seen' OR line::text LIKE %s)", [uuid.UUID(q), uuid.UUID(s)], f"%{mark}%")[0][0] == 0
    # no table but its own holds a trace
    for (t,) in sql("SELECT table_name FROM information_schema.tables WHERE table_schema='public' AND table_type='BASE TABLE' AND table_name<>'ble_rows'"):
        assert sql(f'SELECT count(*) FROM "{t}" x WHERE x::text LIKE %s OR x::text LIKE %s', f"%{mark}%", f"%{a}%")[0][0] == 0, t


def test_gone_after_a_day(owner, phone):
    a = "AA:00:00:00:00:06"
    r = [heard(a, at=now() - MIN), heard(a)]
    phone.send(r)
    sql("UPDATE ble_rows SET at=now()-interval '1 day 1 second' WHERE id=%s", r[0]["id"])
    # the worker isn't running here, and still nothing old is shown
    assert owner.get(f"/api/ble/{r[0]['id']}").status_code == 404
    assert find(owner, a)["n"] == 1 and len(owner.get(f"/api/ble/{r[1]['id']}").json()["changes"]) == 1
    n = owner.get("/api/cleaning").json()["keep"][-1]
    assert n["name"] == "Bluetooth" and n["days"] == 1 and n["fixed"] and n["records"] == sql("SELECT count(*) FROM ble")[0][0]
    # no setting makes it longer
    sql("UPDATE ble_rows SET at=now()-interval '1 day 1 second' WHERE id=%s", r[0]["id"])
    assert owner.put("/api/cleaning", json={"keep": {"Bluetooth": 30}}).status_code == 200
    assert owner.get("/api/cleaning").json()["keep"][-1]["days"] == 1
    assert owner.get(f"/api/ble/{r[0]['id']}").status_code == 404
    # the worker deletes at once, and then every minute, while its other jobs are stuck
    inside("from backchatter import worker", "async def stuck(): await asyncio.sleep(60)", "worker.starter = stuck", "t = asyncio.create_task(worker.forget())", "await asyncio.sleep(1.5)",
           "assert not t.done()", "t.cancel()")
    assert sql("SELECT count(*) FROM ble_rows WHERE id=%s", r[0]["id"])[0][0] == 0 and find(owner, a)
    assert next(j for j in owner.get("/api/cleaning").json()["jobs"] if j["name"] == "bluetooth cleaning")["ok"]
    owner.put("/api/cleaning", json={"keep": {}})


def test_the_apps_word_for_a_payment_card(owner, phone):
    r = rec("nfc.read", {"kind": "Payment card", "uid": "04FF", "fields": {"Number": "4111"}})
    assert phone.send([r]).json()["stored"] == 1
    assert owner.get(f"/api/records/{r['id']}").json()["body"] == {"type": "Payment card"}


def test_backups_leave_it_out(owner, phone, monkeypatch, tmp_path):
    """The arguments the real backup uses. With a pg_dump as new as the server, also a real dump."""
    from backchatter import worker
    asked = []

    async def sh(*args, **_):
        asked.append(args)
        raise RuntimeError("enough")

    monkeypatch.setenv("BACKUP_RECIPIENT", "age1x")
    monkeypatch.setattr(worker, "sh", sh)
    monkeypatch.setattr(worker.config, "BACKUPS", tmp_path)
    with pytest.raises(RuntimeError, match="enough"):
        asyncio.run(worker.backup())
    flags = [x for x in asked[0][1:] if not x.startswith(("--file", "--format"))]
    assert flags == ["--exclude-table-data=packet_*", "--exclude-table-data=ble_rows"]
    phone.send([heard("AA:00:00:00:00:07", name="quokka"), rec("event", {"title": "in the dump"})])
    dump = subprocess.run([*os.environ.get("TEST_PG_DUMP", "pg_dump").split(), *flags, os.environ.get("TEST_PG_DUMP_URL", os.environ["DATABASE_URL"]).replace("{db}", os.environ["DATABASE_URL"].rsplit("/", 1)[1])],
                          capture_output=True, text=True)
    if "version mismatch" in dump.stderr:
        pytest.skip("pg_dump here is older than the database")
    assert dump.returncode == 0, dump.stderr
    assert "in the dump" in dump.stdout and "quokka" not in dump.stdout and "CREATE TABLE public.ble_rows" in dump.stdout


def test_live_and_what_the_server_takes(services, owner, phone):
    from websockets.sync.client import connect
    assert phone.ask("server")["takes"] == ["scan", "ble", "packets", "wifi.link"]
    many = [{"address": f"BB:00:00:00:{i // 256:02X}:{i % 256:02X}", "dbm": -70, "raw": B64("ab" * 60), "fields": {"Kind": "Phone"}} for i in range(500)]
    got, ready = [], threading.Event()

    def watch():
        with owner.stream("GET", "/api/live") as r:
            for x in r.iter_lines():
                if x.startswith("data: "):
                    got.append(json.loads(x[6:]))
                    ready.set()
                    if got[-1]["type"] == "scan" and got[-1]["tool"] == "ble":
                        return

    w = threading.Thread(target=watch, daemon=True)
    w.start()
    assert ready.wait(10)
    rows = sql("SELECT count(*) FROM ble_rows")[0][0]
    t = now()
    with connect(services["ingest"].replace("http", "ws") + "/ingest/v1/live", additional_headers={**LAB, **phone.headers("live", str(uuid.uuid4()), t)}) as ws:
        ident, when, body = phone.batch([{"kind": "scan", "tool": "ble", "at": t, "body": {"devices": many}}], purpose="live")
        head = json.dumps({"id": ident, "time": when, "sig": phone.sign("live", ident, when, body)}).encode()
        ws.send(len(head).to_bytes(2, "big") + head + body)
        assert json.loads(ws.recv())["refused"] == []
        w.join(2)
        ident, when, body = phone.batch([{"kind": "scan", "tool": "ble", "at": now(), "body": {}, "ended": True}], purpose="live")
        head = json.dumps({"id": ident, "time": when, "sig": phone.sign("live", ident, when, body)}).encode()
        ws.send(len(head).to_bytes(2, "big") + head + body)
        ws.recv()
    assert got[-1]["type"] == "scan" and len(got[-1]["body"]["devices"]) == 500
    assert sql("SELECT count(*) FROM ble_rows")[0][0] == rows


def test_nfc_reads_with_steps(owner, phone):
    steps = [{"name": "Authenticate", "sent": B64("1bffffffff"), "got": B64("0000"), "ok": True, "ms": 4}, {"name": "Read page 4", "sent": B64("3004"), "got": None, "ok": False, "ms": 2}]
    a = rec("nfc.read", {"type": "NTAG215", "uid": "04A1", "tag": "t1", "fields": {"Counter": 7, "Password": "hunter22"}, "unknown": ["Pages 130 to 134"], "steps": steps})
    card = rec("nfc.read", {"type": "Payment card 4111 1111 1111 1111", "uid": "04FF", "fields": {"Number": "4111"}, "steps": steps, "holder": "Ana"}, place={"lat": 1, "lon": 2}, files=["sha256:" + "a" * 64])
    bad = [rec("nfc.read", {"type": "NTAG", "steps": x}) for x in ("no", ["no"], [{"sent": "?"}], [{"sent": 5}])]
    r = phone.send([a, card, *bad]).json()
    assert (r["stored"], r["refused"]) == (2, 4)
    got = owner.get(f"/api/records/{a['id']}").json()["body"]
    assert got["steps"] == steps and got["fields"] == {"Counter": 7, "Password": "[removed]"}
    c = owner.get(f"/api/records/{card['id']}").json()
    assert c["body"] == {"type": "Payment card"} and c["lat"] is None and c["files"] == []
    listed = {x["id"]: x for x in owner.get("/api/nfc/reads").json()}
    assert listed[a["id"]]["steps"] == 2 and "steps" not in listed[a["id"]]["body"] and listed[card["id"]]["steps"] == 0
    assert sql("SELECT words FROM records WHERE id=%s", a["id"])[0][0].find(steps[0]["sent"].lower()) < 0
    assert owner.get("/api/nfc/reads", params={"device": "ph_x"}).json() == []


def test_removing_a_phone_takes_its_bluetooth_along(owner, services):
    from .phone import Phone
    p = Phone(services["ingest"], "Spare", headers=LAB)
    p.pair(owner.post("/api/devices/code").json())
    owner.patch(f"/api/devices/{p.device}", json={"confirm": True})
    p.send([heard("AA:00:00:00:00:08")])
    assert find(owner, "AA:00:00:00:00:08")
    assert owner.request("DELETE", f"/api/devices/{p.device}", params={"records": True}).json()["deleted"] == 1
    assert not find(owner, "AA:00:00:00:00:08")
