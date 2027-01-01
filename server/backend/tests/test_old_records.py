"""Records that an older version let in, and what is left of a record once the owner deletes it."""

import json
import os
import subprocess
import sys
import uuid
from importlib import resources

import psycopg

from .conftest import ADMIN, LAB, inside
from .packet_phone import PHONE, Stream, udp, us
from .phone import now, rec, uuid7

NET = "203.0.113.7"


def sql(q, *a, url=None):
    with psycopg.connect(url or os.environ["DATABASE_URL"]) as c:
        r = c.execute(q, a)
        return r.fetchall() if r.description else r.rowcount


def old(phone, kind, body, evidence=False, url=None, device=None, host=None):
    """As the first version stored it: without a look at the numbers."""
    ident = str(uuid.uuid4())
    sql("INSERT INTO records (id,device,kind,v,rev,at,body,app,host,evidence,bytes,words) VALUES (%s,%s,%s,1,0,now(),%s,%s,%s,%s,1,'')",
        ident, device or phone.device, kind, json.dumps(body), body.get("app"), host, evidence, url=url)
    return ident


def test_an_update_from_the_first_version(env):
    """Everything after 001 and 002 runs over its records, whatever is in them."""
    name = f"bc_{uuid.uuid4().hex[:8]}"
    with psycopg.connect(ADMIN, autocommit=True) as c:
        c.execute(f"CREATE DATABASE {name}")
    url = ADMIN.rsplit("/", 1)[0] + f"/{name}"
    try:
        with psycopg.connect(url) as c:
            c.execute("CREATE TABLE migrations (name text PRIMARY KEY, at timestamptz DEFAULT now())")
            for f in ("001_start.sql", "002_plain_lan.sql"):
                c.execute((resources.files("backchatter.migrations") / f).read_text())
                c.execute("INSERT INTO migrations (name) VALUES (%s)", (f,))
            c.execute("INSERT INTO devices (id,name,sign_key,seal_key,digits) VALUES ('d','d',''::bytea,''::bytea,'')")
        wild = {"app": "a", "ms": 12.75, "in": "a lot", "out": "9" * 400, "link": "12"}
        plain, proof = (old(None, "flow", wild, e, url, "d") for e in (False, True))
        old(None, "flow", {"app": "a", "link": "".join(uuid.uuid4().hex for _ in range(300))}, False, url, "d")
        subprocess.run([sys.executable, "-c", "import asyncio\nfrom backchatter import db\nasync def go():\n async with db.lifespan(): pass\nasyncio.run(go())"],
                       check=True, timeout=60, env={**os.environ, "DATABASE_URL": url})
        assert sql("SELECT body FROM records WHERE id=%s", plain, url=url)[0][0] == {"app": "a", "ms": 13, "link": "12"}
        assert sql("SELECT body FROM records WHERE id=%s", proof, url=url)[0][0] == wild
    finally:
        with psycopg.connect(ADMIN, autocommit=True) as c:
            c.execute(f"DROP DATABASE {name} WITH (FORCE)")


def test_pages_open_over_old_records(owner, phone):
    app, big = "com.old", int("9" * 400)
    ids = [old(phone, "flow", {"app": app, "out": v, "in": v, "ms": v, "link": link}, True, host="old.example")
           for v, link in ((big, "12"), ("x", "-" * 36), (12.75, "x" * 9000), (100, 12), (None, None), (1e-300, "mobile"))]
    ids += [old(phone, "sat.seen", {"sats": [{"system": "GPS", "svid": 31, "cn0": v, "used": True}]}, True) for v in (big, 1e-300, "x", 41.5)]
    ids += [old(phone, kind, {"bssid": "02:00:00:00:00:99", "mcc": 1, "mnc": 1, "tac": 1, "cid": 99, "dbm": v, "channel": v, "ta": v, "ssid": "old", "radio": "LTE"}, True)
            for kind in ("wifi.seen", "tower.seen") for v in (big, "x", 12.75, 7)]
    try:
        for p in ("wifi/links", "apps", f"apps/{app}", "track/sat/GPS-31", "track/server/old.example", f"track/flow/{ids[0]}", "track/wifi/02:00:00:00:00:99",
                  "track/cell/1-1-1-99", "towers", "wifi", "overview", "history/sites", "timeline?day=2027-01-01T00:00:00Z",
                  f"compare?by=device&left={phone.device}&right=x"):
            r = owner.get(f"/api/{p}")
            assert r.status_code == 200, (p, r.text[:300])
        assert next(a for a in owner.get("/api/apps").json() if a["pkg"] == app)["out"] == 113  # 12.75 rounded, and 100
        assert [x["v"] for x in owner.get("/api/track/sat/GPS-31").json()["points"]] == [41.5]
    finally:
        sql("DELETE FROM records WHERE id=ANY(%s::uuid[])", ids)


def test_deleting_takes_the_copies_along(owner, phone):
    """The name beside the packets, the line in an AI pack and what the model read. Evidence keeps all of its own."""
    gone, stays = ({"n": n, "id": uuid7(), "app": "com.gone", "host": f"{h}.example"} for n, h in ((1, "gone"), (2, "stays")))
    with Stream(phone, headers=LAB) as s:
        s.send(str(uuid.uuid4()), 1, [(n, us(), udp(PHONE, 1, NET, 9, os.urandom(50))) for n in (1, 2)], flows=[gone, stays])
    phone.send([rec("flow", {"app": "com.gone", "host": x["host"], "browser": True}, at=now()) | {"id": x["id"]} for x in (gone, stays)])
    owner.patch(f"/api/records/{stays['id']}", json={"evidence": True})
    run = str(uuid.uuid4())
    sql("INSERT INTO ai_runs (id,question,source,provider,model) VALUES (%s,'q','{}','ollama','m')", run)
    for n, x in enumerate((gone, stays)):
        sql("INSERT INTO ai_pack (run,n,record,kind,at,line) VALUES (%s,%s,%s,'flow',now(),%s)", run, n, x["id"], json.dumps({"host": x["host"]}))
    sql("INSERT INTO ai_steps (run,n,title,tool,args,result) VALUES (%s,1,'t','records','{\"host\":\"gone.example\"}','gone.example')", run)
    names = lambda: {h for h, in sql("SELECT host FROM packet_flows WHERE app='com.gone'")}  # noqa: E731
    assert names() == {"gone.example", "stays.example"}
    assert owner.post("/api/history/forget", json={"site": "example"}).json()["deleted"] >= 1
    assert names() == {"stays.example"}
    assert [str(r) for r, in sql("SELECT record FROM ai_pack WHERE run=%s", run)] == [stays["id"]]
    assert "gone" not in str(sql("SELECT args,result FROM ai_steps WHERE run=%s", run))
    owner.patch(f"/api/records/{stays['id']}", json={"evidence": False})
    assert owner.delete(f"/api/records/{stays['id']}").status_code == 200
    assert names() == set() and sql("SELECT count(*) FROM ai_pack WHERE run=%s", run)[0][0] == 0


def test_a_removed_phone_leaves_nothing_but_evidence(owner, phone):
    """On a phone of its own, without going through the page that removes it for good."""
    other = "d_" + uuid.uuid4().hex[:8]
    sql("INSERT INTO devices (id,name,sign_key,seal_key,digits) VALUES (%s,'other',''::bytea,''::bytea,'')", other)
    proof, _ = old(None, "flow", {"app": "a"}, True, device=other), old(None, "flow", {"app": "a"}, device=other)
    for title, e in (("loose", []), ("proved", [proof])):
        sql("INSERT INTO findings (id,device,title,evidence,at) VALUES (%s,%s,%s,%s::uuid[],now())", str(uuid.uuid4()), other, title, e)
    run = sql("INSERT INTO packet_runs (device,run) VALUES (%s,gen_random_uuid()) RETURNING id", other)[0][0]
    sql("INSERT INTO packet_flows (run,n,record,app,host) VALUES (%s,1,%s,'a','kept'),(%s,2,gen_random_uuid(),'a','left')", run, proof, run)
    inside("from backchatter import forget", f"assert await forget.device('{other}') == 1")
    assert sql("SELECT title FROM findings WHERE device=%s", other) == [("proved",)]
    assert sql("SELECT host FROM packet_flows WHERE run=%s", run) == [("kept",)]
    assert sql("SELECT count(*) FROM records WHERE device=%s", other) == [(1,)]


def test_one_bad_file_does_not_stop_the_backup(owner, phone, tmp_path):
    """The dump and encryption are stand-ins here. server/e2e/backup.sh runs the real ones."""
    good, empty, missing = (uuid.uuid4().hex.encode() for _ in range(3))
    import hashlib
    from pathlib import Path
    shas = [hashlib.sha256(x).hexdigest() for x in (good, empty, missing)]
    for sha, data in zip(shas, (good, b"", None), strict=True):
        sql("INSERT INTO files (sha,size,parts,have,complete) VALUES (%s,32,1,'{0}',true)", sha)
        p = Path(os.environ["DATA_DIR"]) / "files" / sha[:2] / sha
        p.parent.mkdir(parents=True, exist_ok=True)
        if data is not None:
            p.write_bytes(data)
    (tmp_path / "files").mkdir()
    ancient = tmp_path / "backchatter-2020-01-01_0300.tar.age"
    ancient.write_bytes(b"")
    os.utime(ancient, (1, 1))
    try:
        inside("import os, shutil\nfrom pathlib import Path\nfrom backchatter import config, worker",
               f"config.BACKUPS = Path('{tmp_path}')", "os.environ['BACKUP_RECIPIENT'] = 'age1'",
               "async def sh(*a, **k):",
               "    if a[0] == 'age': shutil.copy(a[-1], a[-2])",
               "    elif a[0] == 'pg_dump': Path(a[-1].removeprefix('--file=')).write_bytes(b'')",
               "worker.sh = sh", "await worker.job('backup', worker.backup)")
        ok, note = sql("SELECT ok,note FROM jobs WHERE name='backup'")[0]
        assert not ok and "is saved" in note and shas[1][:12] in note and shas[2][:12] in note and shas[0][:12] not in note
        assert (tmp_path / "files" / f"{shas[0]}.age").read_bytes() == good and not (tmp_path / "files" / f"{shas[1]}.age").exists()
        assert not ancient.exists() and len(list(tmp_path.glob("backchatter-*.tar.age"))) == 1
    finally:
        sql("DELETE FROM files WHERE sha=ANY(%s)", shas)
        sql("DELETE FROM jobs WHERE name='backup'")
