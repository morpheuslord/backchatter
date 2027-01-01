"""The phone's own connections: what the app sends, and what the page gets to see of it."""

import os
import time
import uuid
from datetime import UTC, datetime

import psycopg
import pytest

from .conftest import inside
from .phone import now, rec

SEC, MIN, HOUR, DAY = 1000, 60_000, 3_600_000, 86_400_000


def sql(q, *a):
    with psycopg.connect(os.environ["DATABASE_URL"]) as c:
        r = c.execute(q, a)
        return r.fetchall() if r.description else r.rowcount


def joined(at, left=None, ident=None, rev=1, signal=None, **body):
    r = rec("wifi.link", {"ssid": "TestLab", "bssid": "02:11:22:33:44:55", "security": "WPA2", "channel": 6, "joined": at, "signal": signal if signal is not None else [[at, -50]],
                          **({"left": left, "why": "lost"} if left else {}), **body}, at, rev=rev)
    return r | ({"id": ident} if ident else {})


def flow(at, link=None, host="a.example", app="com.links", **body):
    return rec("flow", {"app": app, "host": host, "ip": "203.0.113.5", "port": 443, "out": 100, "in": 1000, "ms": 5000, **({"link": link} if link is not None else {}), **body}, at)


def sent(phone, *records):
    r = phone.send(list(records)).json()
    assert r["refused"] == 0, r
    return r


def links(owner, **q):
    return owner.get("/api/wifi/links", params=q).json()


@pytest.fixture(autouse=True)
def empty(phone):
    sql("DELETE FROM records WHERE kind IN ('wifi.link','flow','http')")


def test_it_changes_while_it_lasts(owner, phone):
    t = now() - 2 * MIN
    a = joined(t)
    sent(phone, a, flow(t + 1, a["id"]))
    e = links(owner)["links"][0]
    assert (e["key"], e["state"], e["ssid"], e["signal"], e["sums"]["n"]) == (a["id"], "on", "TestLab", [t, -50], 1)
    newer = joined(t, ident=a["id"], rev=2, signal=[[t, -50], [t + MIN, -61]])
    sent(phone, newer)
    assert sent(phone, a)["duplicate"] == 1  # an older one that comes late changes nothing
    assert links(owner)["links"][0]["signal"] == [t + MIN, -61]
    assert owner.patch(f"/api/records/{a['id']}", json={"evidence": True}).status_code == 200
    sent(phone, joined(t, t + 90 * SEC, a["id"], 3, [[t, -50], [t + MIN, -61]]), flow(t + 2, a["id"], blocked=True))
    d = owner.get(f"/api/wifi/links/{a['id']}").json()
    assert (d["state"], d["left"], d["why"], d["readings"]) == ("left", t + 90 * SEC, "lost", [[t, -50], [t + MIN, -61]])
    assert (d["sums"]["n"], d["sums"]["blocked"], d["sums"]["out"], d["sums"]["in"]) == (2, 1, 200, 2000)
    assert sql("SELECT evidence FROM records WHERE id=%s", a["id"])[0][0]  # still evidence after a newer version


def test_the_apps_own_numbers(owner, phone):
    """The app names the record `wifi:7` and its flows say 7, in whichever order they come."""
    t = now() - MIN
    first = flow(t + 1, "7")
    r = sent(phone, first)
    assert links(owner)["links"][0]["what"] == "unsent"
    r = sent(phone, joined(t, ident="wifi:7"), flow(t + 2, 7), flow(t + 3, "wifi:7"))
    assert r["records"][0] == {"id": "wifi:7", "is": "stored"}  # the phone finds its own name in the receipt
    got = links(owner)["links"]
    assert len(got) == 1 and got[0]["what"] == "wifi" and got[0]["sums"]["n"] == 3
    assert owner.get(f"/api/records/{first['id']}").json()["body"]["link"] == got[0]["key"]
    assert sent(phone, joined(t, t + 9, "wifi:7", 2))["stored"] == 1 and links(owner)["links"][0]["state"] == "left"


def test_an_end_that_never_came(owner, phone):
    t = now() - HOUR
    old, late = joined(t), joined(t + 2 * MIN)
    sent(phone, old)
    assert links(owner)["links"][0]["state"] == "quiet"  # an hour without a reading
    fresh = joined(now() - SEC)
    sent(phone, late, fresh)
    assert [e["state"] for e in links(owner)["links"]] == ["on", "quiet", "quiet"]


def test_mobile_and_not_known_by_day(owner, phone):
    day = int(datetime(2026, 12, 20, 12, tzinfo=UTC).timestamp() * 1000)
    sent(phone, flow(day, "mobile"), flow(day + HOUR, "mobile"), flow(day + 11 * HOUR, "mobile"), flow(day - DAY, "mobile"), flow(day), flow(day + 1, "ethernet"), flow(day + 2, ""))
    got = links(owner)["links"]
    assert [(e["what"], e["day"], e["sums"]["n"]) for e in got] == [("mobile", "2026-12-20", 3), ("none", "2026-12-20", 3), ("mobile", "2026-12-19", 1)]
    # the same flows, in the owner's own days: 23:00 UTC is already tomorrow there
    got = links(owner, zone="Asia/Kolkata")["links"]
    assert [(e["what"], e["day"], e["sums"]["n"]) for e in got] == [("mobile", "2026-12-21", 1), ("mobile", "2026-12-20", 2), ("none", "2026-12-20", 3), ("mobile", "2026-12-19", 1)]
    d = owner.get(f"/api/wifi/links/{got[1]['key']}", params={"zone": "Asia/Kolkata"}).json()
    assert d["sums"]["n"] == 2 and d["day"] == "2026-12-20" and d["readings"] == []
    assert owner.get("/api/wifi/links", params={"zone": "Mars/Base"}).status_code == 400
    assert links(owner, device="ph_other")["links"] == []


def test_pages_hold_everything_once(owner, phone):
    t = now() - 30 * DAY
    sent(phone, *[joined(t + i * DAY, t + i * DAY + HOUR) for i in range(9)], *[flow(t + i * DAY + j * HOUR, "mobile") for i in range(9) for j in range(0, 20, 5)], flow(t, str(uuid.uuid4())))
    whole = [e["key"] for e in links(owner, limit=100)["links"]]
    seen, before = [], None
    while True:
        p = links(owner, limit=4, **({"before": before} if before else {}))
        seen += [e["key"] for e in p["links"]]
        if not (before := p["next"]):
            break
    assert seen == whole and len(set(whole)) == len(whole) >= 19


def test_what_was_exchanged(owner, phone):
    t = now() - HOUR
    a = joined(t, t + 30 * MIN)
    http = lambda at, host="a.example", app="com.links": rec("http", {"app": app, "host": host, "method": "GET", "path": "/"}, at)  # noqa: E731
    yes = http(t + 2 * SEC)
    sent(phone, a, flow(t, a["id"]), flow(t + MIN, a["id"], "b.example", blocked=True), flow(t + 2 * MIN, a["id"], None, "com.other"), flow(t + 10 * MIN, "mobile", "c.example"),
         flow(t + 20 * MIN, a["id"], "d.example"), flow(t + 20 * MIN, "mobile", "d.example"),
         yes, http(t + 9 * SEC), http(t + 10 * MIN + 1, "c.example"), http(t + 2 * SEC, app="com.other"), http(t + 20 * MIN + 1, "d.example"))
    d = owner.get(f"/api/wifi/links/{a['id']}").json()
    assert [(x["app"], x["n"], x["blocked"], x["servers"]) for x in d["apps"]] == [("com.links", 3, 1, 3), ("com.other", 1, 0, 1)]
    assert {(x["host"], x["ip"]) for x in d["servers"]} == {("a.example", None), ("b.example", None), ("d.example", None), (None, "203.0.113.5")}
    # only the one during this connection's own flow: not after it ended, not another app's, not one that fits mobile data as well
    assert [(x["app"], x["host"], x["n"], x["id"]) for x in d["requests"]] == [("com.links", "a.example", 1, yes["id"])]
    f = owner.get(f"/api/wifi/links/{a['id']}/flows").json()
    assert len(f["flows"]) == 4 and f["next"] is None
    assert len(owner.get(f"/api/wifi/links/{a['id']}/flows", params={"blocked": True}).json()["flows"]) == 1


def test_wrong_records(owner, phone):
    t = now()
    bad = [joined(t, signal="loud"), joined(t, ssid={"a": 1}), joined(t, left="later"), joined(t, left=9e17), joined(t, ident="wifi:x")]
    assert phone.send(bad).json()["refused"] == 5
    odd = joined(t, left=0, signal=[[t + 1, -70], ["x", 1], [t, -50], [1], None, [t, True]])
    odd["body"] |= {"left": 0, "ssid": "a\0b"}
    sent(phone, odd, flow(t, True), flow(t, {"a": 1}), flow(t, None, ms="long", out="many"))
    d = owner.get(f"/api/wifi/links/{odd['id']}").json()
    assert d["readings"][0] == [t, -50] and d["readings"][-1] == [t + 1, -70] and "left" not in d
    assert links(owner)["links"][1]["what"] == "none"
    for key in ("x", "mobile_ph", "mobile_a_b", "unsent_a_b", "none_x_2026-99-01"):
        assert owner.get(f"/api/wifi/links/{key}").status_code == 400, key
    assert owner.get(f"/api/wifi/links/{uuid.uuid4()}").status_code == 404
    assert owner.get("/api/wifi/links", params={"before": "x"}).status_code == 400


def test_the_rules_of_other_records(owner, phone):
    t = now()
    a = joined(t, ssid="zebrafish", signal=[[t - i * 1000, -50] for i in range(500)])
    f = flow(t, a["id"])
    sent(phone, a, f)
    hit = next(x for x in owner.get("/api/search", params={"q": "zebrafish"}).json())
    assert (hit["page"], hit["ref"], hit["title"]) == ("wifi", a["id"], "zebrafish")
    day = owner.get("/api/timeline", params={"day": datetime.now(UTC).strftime("%Y-%m-%dT00:00:00Z")}).json()
    assert all("signal" not in x["body"] for x in day["items"]) and any(x["id"] == a["id"] for x in day["items"])
    assert "signal" not in owner.get("/api/records", params={"kind": "wifi.link"}).json()["records"][0]["body"]
    assert len(owner.get(f"/api/records/{a['id']}").json()["body"]["signal"]) == 500
    assert next(g for g in owner.get("/api/cleaning").json()["keep"] if g["name"] == "Wi-Fi networks")["records"] >= 1
    # no pack for an AI says which networks the phone was on, or what ran over them
    run = str(uuid.uuid4())
    sql("INSERT INTO ai_runs (id,question,source,provider,model) VALUES (%s,'q','{}','ollama','m')", run)
    inside("import uuid\nfrom backchatter.ai_api import build", f"await build(uuid.UUID('{run}'), {{'days': 7}})")
    assert sql("SELECT count(*) FROM ai_pack WHERE run=%s AND record=%s", run, f["id"])[0][0] == 1
    assert sql("SELECT count(*) FROM ai_pack WHERE run=%s AND (kind='wifi.link' OR line ? 'link' OR line::text LIKE '%%zebrafish%%')", run)[0][0] == 0


@pytest.mark.skipif(not os.environ.get("MANY"), reason="1,000,000 flows take a minute. MANY=1 runs it")
def test_many(owner, phone):
    t = now() - 60 * DAY
    sent(phone, *[joined(t + i * 2 * HOUR, t + i * 2 * HOUR + HOUR, f"wifi:{i}") for i in range(500)])
    ids = [str(r[0]) for r in sql("SELECT id FROM records WHERE kind='wifi.link' ORDER BY at")]
    sql("""INSERT INTO records (id,device,kind,at,app,host,body,bytes)
           SELECT gen_random_uuid(), %s, 'flow', now()-make_interval(secs=>i*5), 'com.app'||i%%40, 'h'||i%%900||'.example',
             jsonb_build_object('app','com.app'||i%%40,'out',i%%9000,'in',i,'ms',900) || CASE i%%3 WHEN 0 THEN '{"link":"mobile"}' WHEN 1 THEN '{}' ELSE jsonb_build_object('link', (%s::text[])[1+i%%500]) END, 300
           FROM generate_series(1,1000000) i""", phone.device, ids)
    sql("ANALYZE records")
    for what, path in (("list", "/api/wifi/links"), ("one", f"/api/wifi/links/{ids[7]}"), ("its flows", f"/api/wifi/links/{ids[7]}/flows")):
        a = time.time()
        r = owner.get(path)
        print(f"\n{what}: {time.time() - a:.3f} s")
        assert r.status_code == 200 and time.time() - a < 2
    key = next(e["key"] for e in owner.get("/api/wifi/links").json()["links"] if e["what"] == "mobile")
    a = time.time()
    assert owner.get(f"/api/wifi/links/{key}").json()["sums"]["n"] > 1000
    print(f"a day of mobile data: {time.time() - a:.3f} s")
    for q in (f"SELECT count(*) FROM records WHERE kind='flow' AND coalesce(body->>'link','')='{ids[3]}'",):
        assert "records_link" in str(sql("EXPLAIN " + q))
