"""One thing over time: how readings join into one history, where it breaks, and that thinning keeps every peak."""

from datetime import datetime

import pytest

from .conftest import inside
from .phone import now, rec

T = now() - 3 * 3_600_000
SENT: list[str] = []
HERE = {"lat": 52.5, "lon": 13.4, "rounded_m": 1000}


def ms(t: str) -> int:
    return round(datetime.fromisoformat(t).timestamp() * 1000)


@pytest.fixture(scope="module", autouse=True)
def tidy(services):
    """Other tests count the towers and networks of their own."""
    yield
    inside("", f"await db.run('DELETE FROM records WHERE id::text = ANY(%s) OR body->>%s = %s', {SENT!r}, 'bssid', 'many')")


def send(phone, records):
    SENT.extend(r["id"] for r in records)
    r = phone.send(records).json()
    assert r["refused"] == 0, r


def test_a_satellite_is_one_reading_a_moment(owner, phone):
    def sky(at, *sats):
        return rec("sat.seen", {"sats": [dict(zip(("system", "svid", "cn0", "az", "el", "used"), s, strict=True)) for s in sats]}, at, place=HERE)

    send(phone, [sky(T, ("Galileo", 11, 31.5, 120.4, 40, False), ("Galileo", 11, 38, 120.4, 40, True), ("GPS", 11, 45, 1, 1, True)),
                 sky(T + 1500, ("Galileo", 11, 36, 121, 41, False)),
                 sky(T + 3000, ("Galileo", 11, 0, 121, 41, False)),  # listed without a signal is not heard
                 sky(T + 600_000, ("Galileo", 11, 20, 130, 50, False))])
    t = owner.get("/api/track/sat/Galileo-11").json()
    assert [(ms(p["at"]), p["v"]) for p in t["points"]] == [(T, 38), (T + 1500, 36), (T + 600_000, 20)]
    a = t["points"][0]
    assert (a["all"], a["used"], a["az"], a["el"], a["lat"], a["rounded_m"], a["device"]) == ([38, 31.5], True, 120.4, 40, 52.5, 1000, phone.device)
    assert (ms(t["first"]), ms(t["last"]), t["unit"], t["thinned"]) == (T, T + 600_000, "dB-Hz", False)
    # Nothing is filled in between: ten minutes of silence end one spell and start another.
    assert [(s["n"], ms(s["from"])) for s in t["spells"]] == [(1, T + 600_000), (2, T)]
    assert owner.get("/api/track/sat/GPS-11").json()["points"][0]["v"] == 45
    assert owner.get("/api/track/sat/Galileo-12").json() | {"gap_s": 0} == {
        "readings": 0, "first": None, "last": None, "gap_s": 0, "between": 0, "spells_total": 0, "spells": [], "points": [], "thinned": False,
        "what": "sat", "id": "Galileo-12", "unit": "dB-Hz"}
    assert owner.get("/api/track/sat/GPS-1' || 1").status_code == 404


def test_towers_and_networks_use_the_ids_of_their_pages(owner, phone):
    def cell(at, dbm, **k):
        return rec("tower.seen", {"radio": "LTE", "mcc": 262, "mnc": 2, "tac": 9, "cid": 801, "dbm": dbm} | k, at)

    def net(at, dbm):
        return rec("wifi.seen", {"ssid": "Track", "bssid": "02:aa:00:00:00:01", "channel": 6, "dbm": dbm, "security": "WPA2"}, at)

    send(phone, [*(cell(T + i * 10_000, -80 - i) for i in range(5)), *(cell(T + 1_800_000 + i * 10_000, -70) for i in range(3)), cell(T, "weak"), cell(T, -60, cid=802)])
    ident = next(c["cell"] for c in owner.get("/api/towers").json()["cells"] if c["cid"] == "801")
    t = owner.get(f"/api/track/cell/{ident}").json()
    assert t["readings"] == 8 and t["gap_s"] == 40 and t["points"][0]["radio"] == "LTE"
    assert [(s["n"], ms(s["from"]), ms(s["to"]), s["low"], s["high"]) for s in t["spells"]] == [
        (3, T + 1_800_000, T + 1_820_000, -70, -70), (5, T, T + 40_000, -84, -80)]
    # A window shows only its part, and still says when it was heard first and last.
    at = [datetime.fromtimestamp((T + x) / 1000).astimezone().isoformat() for x in (15_000, 35_000)]
    w = owner.get(f"/api/track/cell/{ident}", params={"from": at[0], "to": at[1]}).json()
    assert ([p["v"] for p in w["points"]], w["between"], w["readings"], ms(w["first"]), len(w["spells"])) == ([-82, -83], 2, 8, T, 1)
    send(phone, [net(T, -50), net(T + 20_000, -55)])
    assert [p["v"] for p in owner.get("/api/track/wifi/02:aa:00:00:00:01").json()["points"]] == [-50, -55]
    assert owner.get("/api/track/wifi/02:aa:00:00:00:01?device=other").json()["readings"] == 0


def test_a_connection_shows_all_of_its_app_and_server(owner, phone):
    a, b = (rec("flow", {"app": "com.track", "host": "Api.Track.example", "out": n, "in": 1000, "ms": 20}, T + n) for n in (1, 2))
    c, d = rec("flow", {"app": "com.other", "host": "api.track.example"}, T), rec("flow", {"app": "com.track", "ip": "192.0.2.7", "out": 5}, T)
    send(phone, [a, b, c, d])
    t = owner.get(f"/api/track/flow/{b['id']}").json()
    assert [(p["id"], p["v"], p["out"], p["app"]) for p in t["points"]] == [(a["id"], 1001, 1, "com.track"), (b["id"], 1002, 2, "com.track")]
    whole = owner.get("/api/track/server/api.track.example").json()
    assert whole["readings"] == 3 and next(p for p in whole["points"] if p["id"] == c["id"])["v"] is None  # no size sent, none made up
    assert [p["id"] for p in owner.get(f"/api/track/flow/{d['id']}").json()["points"]] == [d["id"]]
    for gone in ("nothing", "00000000-0000-4000-8000-000000000000"):
        assert owner.get(f"/api/track/flow/{gone}").status_code == 404
    assert owner.get("/api/track/ble/x").status_code == 422


def test_many_readings_are_thinned_without_losing_a_peak(owner, phone):
    inside("", "await db.run('''INSERT INTO records (id,device,kind,at,body,bytes) SELECT gen_random_uuid(), %s, 'wifi.seen', now()-i*interval '5 s', "
               "jsonb_build_object('bssid','many','dbm', CASE i WHEN 7777 THEN -11 WHEN 12345 THEN -99 ELSE -60-mod(i,7) END), 90 FROM generate_series(1,20000) i''', "
               f"{phone.device!r})")
    t = owner.get("/api/track/wifi/many").json()
    v = [p["v"] for p in t["points"]]
    assert t["thinned"] and t["readings"] == t["between"] == 20_000 and 300 < len(v) <= 600 and min(v) == -99 and max(v) == -11
    assert t["points"][0]["at"] >= t["first"] and t["points"][-1]["at"] == t["last"] and [p["at"] for p in t["points"]] == sorted(p["at"] for p in t["points"])


def test_only_for_the_owner(services):
    import httpx

    assert httpx.get(services["api"] + "/api/track/wifi/x").status_code in (401, 403)
