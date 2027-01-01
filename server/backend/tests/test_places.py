"""Positions of towers, Wi-Fi and Bluetooth, from the readings of every phone together."""

import json
import math
import os
from pathlib import Path

import psycopg
import pytest

from .conftest import LAB
from .phone import now, rec

LA, LO = 51.4800, -0.0100  # Greenwich


def at(east: float, north: float, **more) -> dict:
    return {"lat": LA + north / 111320, "lon": LO + east / 111320 / math.cos(math.radians(LA)), **more}


def tower(cid, dbm, place=None, when=None, **body):
    return rec("tower.seen", {"radio": "LTE", "mcc": "234", "mnc": "99", "tac": 9, "cid": cid, "dbm": dbm, **body}, when, place=place)


def wifi(bssid, dbm, place=None, when=None, **body):
    return rec("wifi.seen", {"ssid": "Net", "bssid": bssid, "channel": 6, "dbm": dbm, "security": "WPA2", **body}, when, place=place)


def ble(address, dbm, place=None, when=None):
    return rec("ble.seen", {"address": address, "dbm": dbm, "name": "Thing"}, when, place=place)


@pytest.fixture(scope="module")
def second(owner, services):
    from .phone import Phone
    p = Phone(services["ingest"], "Second", headers=LAB)
    p.pair(owner.post("/api/devices/code").json())
    assert owner.patch(f"/api/devices/{p.device}", json={"confirm": True}).status_code == 200
    return p


def get(owner, kind, key, **q):
    path, many, name = {"tower": ("towers", "cells", "cid"), "wifi": ("wifi", "networks", "bssid"), "ble": ("ble", "devices", "address")}[kind]
    return next((x for x in owner.get(f"/api/{path}", params=q).json()[many] if x[name] == str(key)), None)


def test_guess_is_the_one_in_the_app():
    """vectors/place.json was written by guess() and walk() of lib/street.dart itself, run with Dart."""
    from backchatter.place import NEAR, TOWER, WALK, guess, walk
    for kind, heard, want, *radio in json.loads((Path(__file__).parents[2] / "vectors" / "place.json").read_text()):
        heard = [tuple(h) for h in heard]
        g = walk(heard, **radio[0], **WALK)[0] if kind == "walk" else guess(heard, **(TOWER if kind == "tower" else NEAR))
        assert (g is None) == (want is None)
        if want:
            assert [g["lat"], g["lon"]] == pytest.approx(want[:2], abs=1e-12) and g["off"] == pytest.approx(want[2], abs=1e-6)


def test_two_phones_place_it_together(owner, phone, second):
    from backchatter.place import NEAR, TOWER, WALK, guess, walk
    for kind, make, key, how, far, top in (("tower", tower, 7001, TOWER, 900, -70), ("wifi", wifi, "02:00:00:00:70:01", None, 40, -50), ("ble", ble, "AA:00:00:00:70:01", NEAR, 30, -60)):
        ring = [(at(far, 0), top), (at(0, far), top - 9), (at(-far, 0), top - 9), (at(0, -far), top - 9), (at(far, 2), top - 20)]
        phone.send([make(key, v, p) for p, v in ring[:2] + ring[4:]] + [make(key, -30, {"lat": 13.5, "lon": 77.0, "rounded_m": 1000}), make(key, -40)])
        second.send([make(key, v, p) for p, v in ring[2:4]])
        r, x = [(p["lat"], p["lon"], v) for p, v in ring], get(owner, kind, key)
        g = guess(r, **how) if how else walk(r, None, 6, **WALK)[0]
        assert {k: x["place"][k] for k in ("places", "phones", "placed", "rounded")} == {"places": 4, "phones": 2, "placed": True, "rounded": False}, kind
        assert [x["place"][k] for k in ("lat", "lon", "off")] == pytest.approx([g["lat"], g["lon"], g["off"]], abs=1e-6)
        one = get(owner, kind, key, device=second.device)["place"]  # one phone alone heard it from two spots
        assert (one["places"], one["phones"], one["placed"]) == (2, 1, False) and ("lat" in one) == (kind != "tower")
        s = owner.get(f"/api/places/{kind}/{x['id']}").json()
        assert s["of"] == 5 and s["spots"][0]["rounded_m"] == 1000 and s["spots"][1]["dbm"] == top
        assert owner.get(f"/api/places/{kind}/{x['id']}", params={"device": second.device}).json()["of"] == 2
    assert owner.get(f"/api/places/other/{x['id']}").status_code == 404


def test_new_readings_move_it_and_deleted_ones_too(owner, phone):
    key = "02:00:00:00:70:02"
    phone.send([wifi(key, -60, at(0, 0)), wifi(key, -60, at(50, 0)), wifi(key, -60, at(25, 40))])
    was = get(owner, "wifi", key)["place"]
    assert was["placed"] and get(owner, "wifi", key)["place"] == was
    r = wifi(key, -40, at(90, 0))
    phone.send([r])
    new = get(owner, "wifi", key)["place"]
    assert new["places"] == 4 and new["lon"] > was["lon"]
    assert owner.delete(f"/api/records/{r['id']}").status_code == 200
    assert get(owner, "wifi", key)["place"] == was


def test_one_spot_has_no_direction(owner, phone):
    # Standing still on the corner of a square gives several squares, and is still one spot.
    for kind, make, key in (("wifi", wifi, "02:00:00:00:70:03"), ("ble", ble, "AA:00:00:00:70:03"), ("tower", tower, 7003)):
        phone.send([make(key, -60, at(e, n)) for e, n in ((0, 0), (9, 0), (0, 9), (9, 9), (-6, -6))])
        p = get(owner, kind, key)["place"]
        assert not p["placed"] and "moves" not in p
    assert "lat" not in p


def test_two_spots_have_no_middle(owner, phone):
    phone.send([wifi("02:00:00:00:70:09", -60, at(0, 0)), wifi("02:00:00:00:70:09", -75, at(100, 0))])
    p = get(owner, "wifi", "02:00:00:00:70:09")["place"]
    assert not p["placed"] and p["lon"] == pytest.approx(LO) and p["places"] == 2


def test_a_straight_walk_does_not_tell_the_side(owner, phone):
    key = "02:00:00:00:70:10"
    phone.send([wifi(key, -60 - abs(i - 2) * 6, at(i * 30, 0)) for i in range(6)])
    p = get(owner, "wifi", key)["place"]
    assert not p["placed"] and p["why"] == "line" and p["lon"] == pytest.approx(at(60, 0)["lon"])
    phone.send([wifi(key, -64, at(90, 40)), wifi(key, -66, at(60, 50))])  # around a corner
    p = get(owner, "wifi", key)["place"]
    assert p["placed"] and "why" not in p
    phone.send([wifi(key, -90, None, channel=100)])  # its new channel makes every distance shorter, also heard without a place
    assert get(owner, "wifi", key)["place"] != p


def test_rounded_places_are_never_precise(owner, phone):
    for kind, make, key in (("wifi", wifi, "02:00:00:00:70:04"), ("ble", ble, "AA:00:00:00:70:04"), ("tower", tower, 7004)):
        phone.send([make(key, -90, {"lat": LA + i / 100, "lon": LO + i % 2 / 100, "rounded_m": 1000}) for i in range(4)])
        p = get(owner, kind, key)["place"]
        assert p["rounded"] and p["off"] >= 1000 and p["placed"] == (kind == "tower")


def test_what_travels_has_no_place(owner, phone, second):
    for kind, make, key in (("wifi", wifi, "02:00:00:00:70:05"), ("ble", ble, "AA:00:00:00:70:05")):
        t = now() - 600_000
        phone.send([make(key, -50, at(i * 400, 0), t + i * 1000) for i in range(6)])
        p = get(owner, kind, key)["place"]
        assert not p["placed"] and p["moves"] == pytest.approx(2000, abs=5)
        assert p["lon"] == pytest.approx(at(2000, 0)["lon"])  # where it was last heard, not the middle
    # A strong one in the open that is weak far away stands still.
    phone.send([wifi("02:00:00:00:70:06", v, at(e, n)) for e, n, v in ((0, 0, -45), (0, 60, -60), (300, 0, -85), (-250, 0, -84))])
    assert get(owner, "wifi", "02:00:00:00:70:06")["place"]["placed"]


def test_tower_from_another_source_and_timing_advance(owner, phone):
    near = [(at(500, 0), 6), (at(0, 500), None), (at(-500, 0), 7), (at(0, -500), None)]
    phone.send([tower(7007, -80, p, ta=ta) for p, ta in near] + [tower(7007, -80, cell_lat=51.481, cell_lon=-0.009, cell_m=300, cell_from="BeaconDB"), tower(7007, -80, cell_lat="x", cell_lon=1)])
    c = get(owner, "tower", 7007)
    assert c["known"] == {"lat": 51.481, "lon": -0.009, "off": 300, "from": "BeaconDB"} and c["place"]["lat"] == pytest.approx(LA, abs=1e-5)
    s = owner.get(f"/api/places/tower/{c['id']}").json()
    assert sorted(r["metres"] for r in s["rings"]) == [468.75, 546.875] and s["rings"][0]["within"] == 78.125


def test_bluetooth_places_go_with_the_day(owner, phone):
    import redis
    key, r = "AA:00:00:00:70:08", redis.from_url(os.environ["REDIS_URL"])
    phone.send([ble(key, -60, at(0, 0)), ble(key, -60, at(40, 0)), ble(key, -60, at(0, 40))])
    assert get(owner, "ble", key)["place"]["places"] == 3 and r.hexists("places:ble:", key) and 0 < r.ttl("places:ble:") <= 60
    with psycopg.connect(os.environ["DATABASE_URL"]) as c:
        c.execute("UPDATE ble_rows SET at=now()-interval '1 day 1 second' WHERE address=%s AND lon>%s", (key, LO + 0.0001))
    assert get(owner, "ble", key)["place"]["places"] == 2
    with psycopg.connect(os.environ["DATABASE_URL"]) as c:
        c.execute("UPDATE ble_rows SET at=now()-interval '1 day 1 second' WHERE address=%s", (key,))
    assert not get(owner, "ble", key) and not r.hexists("places:ble:", key)
