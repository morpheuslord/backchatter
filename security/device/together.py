#!/usr/bin/env python3
"""The app in an Android emulator and the whole server on the same machine, linked through the app's own screens.

  server/backend/.venv/bin/python -I security/device/together.py FOLDER

Runs on a machine of your own, never on GitHub. Needs a booted emulator (Android 15, google_apis) with the release app and
android/probe installed, the server's containers running with DOMAIN=backchatter.test, COMPOSE_PROFILES=lab and
STREET_MAP=false, and these on the machine:

  sudo ip address add 10.0.2.2/32 dev lo; sudo ip address add 10.77.0.1/32 dev lo
  /etc/hosts: 10.0.2.2 backchatter.test, and 10.77.0.1 for before, home, domain, cut, down, reopened, after, live, removed (.shop.test)

10.0.2.2 is how an emulator reaches the machine it runs on. It makes the server's owner and deletes nothing, so never run it
on a server you use.

What counts as the truth is a small web server here: it counts each request that the other app on the phone really made.
"""

import importlib.util
import json
import re
import ssl
import struct
import subprocess
import sys
import threading
import time
from collections import Counter
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SERVER = ROOT / "server"
sys.path.insert(0, str(SERVER / "backend"))
import httpx  # noqa: E402
from tests.passkey import Passkey  # noqa: E402

spec = importlib.util.spec_from_file_location("device_test", Path(__file__).with_name("test.py"))
t = importlib.util.module_from_spec(spec)
spec.loader.exec_module(t)  # its helpers: check, press, screen, and what it learned about emulators
sh, adb, wait, words = t.sh, t.adb, t.wait, t.words

NAME, HOME, SHOP = "backchatter.test", "10.0.2.2", "10.77.0.1"
ORIGIN, PORT, SIZE = f"https://{NAME}", 8100, 20_000
PHASES = ("before", "home", "domain", "cut", "down", "reopened", "after", "live", "removed")
hits: Counter = Counter()


def check(name: str, good, more: str = "") -> bool:
    t.check(name, bool(good), more)
    return bool(good)


class Shop(BaseHTTPRequestHandler):
    """The made-up site that the other app visits. One request on each connection."""

    def do_GET(self):
        hits[self.headers.get("Host", "").split(".")[0]] += 1
        body = (self.path + " ").encode().ljust(SIZE, b".")
        self.send_response(200)
        self.send_header("Content-Length", str(SIZE))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_):
        pass


def compose(*a: str, s: int = 300) -> str:
    r = subprocess.run(["docker", "compose", *a], cwd=SERVER, capture_output=True, text=True, timeout=s)
    return r.stdout + r.stderr


def sql(q: str) -> str:
    return compose("exec", "-T", "postgres", "psql", "-U", "backchatter", "-tAc", q).strip()


class Owner:
    """The owner's browser. It talks to the real front door, with the server's own certificate and a passkey made here."""

    def __init__(self, ca: Path, key: Passkey | None = None):
        self.web = httpx.Client(base_url=ORIGIN, verify=ssl.create_default_context(cafile=str(ca)), timeout=60, trust_env=False,
                                headers={"Origin": ORIGIN, "User-Agent": "Mozilla/5.0 (X11; Linux x86_64) Chrome/140 Safari/537"})
        self.key = key or Passkey(ORIGIN)

    def ask(self, method: str, path: str, body=None, tries: int = 1) -> httpx.Response:
        for n in range(tries):
            try:
                r = self.web.request(method, path, json=body)
                if r.status_code < 500 or n == tries - 1:
                    return r
            except httpx.HTTPError:
                if n == tries - 1:
                    raise
            time.sleep(3)

    def get(self, path: str):
        r = self.ask("GET", path, tries=10)
        r.raise_for_status()
        return r.json()

    def set_up(self, code: str) -> bool:
        o = self.ask("POST", "/api/auth/setup/begin", {"code": code}).json()
        r = self.ask("POST", "/api/auth/setup/finish", {"ticket": o["ticket"], "credential": self.key.create(o["options"]), "name": "Test key", "days": 30})
        return r.status_code == 200

    def prove(self) -> None:
        o = self.ask("POST", "/api/auth/prove/begin").json()
        self.ask("POST", "/api/auth/prove/finish", {"ticket": o["ticket"], "credential": self.key.get(o["options"])}).raise_for_status()

    def flows(self, phase: str) -> list[dict]:
        return self.get(f"/api/records?kind=flow&app={t.PROBE}&host={phase}.shop.test&limit=1000")["records"]


def visit(phase: str, n: int, every: int = 400, stay: bool = True) -> None:
    """The other app asks for a page n times, each on a connection of its own."""
    said = sh(f"am start -f 0x18000000 -n {t.PROBE}/.ProbeActivity --es url 'http://{phase}.shop.test:{PORT}/{phase}' --ei n {n} --ei every {every}")
    if stay:
        if not wait(lambda: hits[phase] >= n, 60):  # did the other app not start, or did it get no connection?
            print(f"      {phase}: {hits[phase]} of {n} after 60 s. am start said: {' '.join(said.split())[:300]}", flush=True)
            print(f"      the other app's process: {t.pid(t.PROBE) or 'none'}, its log: {adb('logcat', '-d', '-v', 'time', '-s', 'Probe:W')[-900:]}", flush=True)
            print("      Android about it: " + "\n      ".join(x[:260] for x in adb("logcat", "-d", "-v", "time", "-s", "ActivityTaskManager:V", "ActivityManager:V", t=90).splitlines() if t.PROBE in x)[-2500:], flush=True)
            print(f"      the phone finds the name: {sh(f'ping -c 1 -W 2 {phase}.shop.test')[:200]}", flush=True)
        time.sleep(3)  # the last connection closes, and the app writes it down


def arrive(owner: Owner, phase: str, s: int) -> None:
    """All connections of a phase are on the server, each once, with the right app and size."""
    began, got = time.time(), []
    while time.time() - began < s:
        got = owner.flows(phase)
        if len(got) >= hits[phase]:
            break
        time.sleep(5)
    print(f"      {phase}: {hits[phase]} connections made, {len(got)} on the server after {time.time() - began:.0f} s", flush=True)
    check(f"Connections made {SAYS[phase]} are all on the server", hits[phase] > 0 and len(got) == hits[phase], f"made {hits[phase]}, there {len(got)}")
    bad = [r["body"] for r in got if not (r["body"].get("in", 0) >= SIZE and r["body"].get("out", 0) > 50 and r["body"].get("port") == PORT and r["body"].get("ip") == SHOP)]
    check(f"  with the right address, port and size ({phase})", bool(got) and not bad, json.dumps(bad[:2]))


SAYS = {"before": "before the server was linked", "home": "over the home address", "domain": "while the home address didn't answer", "cut": "while the server was being cut off",
        "down": "while the server was off", "reopened": "while it was off and after the app was stopped and opened again", "after": "after the server came back", "live": "during a live recording"}


def packets(owner: Owner, began: float) -> dict[str, tuple[int, int, int]]:
    """From the pcap that the owner can download: for each phase how many connections hold the request, how many of these the
    whole answer, and how many the packet that opened them."""
    owner.prove()
    iso = lambda x: time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(x))  # noqa: E731
    r = owner.ask("GET", f"/api/packets/pcap?since={iso(began)}&until={iso(time.time() + 60)}&keys=false")
    if r.status_code != 200:
        print(f"      no packets yet: {r.status_code} {r.text[:200]}", flush=True)
        return {}
    data, at, asked, seen, opened = r.content, 24, {}, {}, set()
    while at + 16 <= len(data):
        size = struct.unpack_from("<I", data, at + 8)[0]
        p = data[at + 16:at + 16 + size]
        at += 16 + size
        if len(p) < 40 or p[0] >> 4 != 4 or p[9] != 6:
            continue
        head = (p[0] & 15) * 4
        src, dst, seq = *struct.unpack_from("!HH", p, head), struct.unpack_from("!I", p, head + 4)[0]
        load = p[head + (p[head + 12] >> 4) * 4:int.from_bytes(p[2:4], "big")]
        if dst == PORT:
            if p[head + 13] & 2:  # a new connection, maybe on a port that was used before
                seen[src] = {}
                opened.add(src)
            if m := re.match(rb"GET /(\w+) ", load):
                if (src, seq) not in asked:
                    asked[(src, seq)] = (m[1].decode(), seen.setdefault(src, {}), src in opened)
                    opened.discard(src)
        elif src == PORT and load:
            seen.setdefault(dst, {})[seq] = len(load)
    out = {}
    for phase, parts, first in asked.values():
        n, whole, begun = out.get(phase, (0, 0, 0))
        out[phase] = (n + 1, whole + (sum(parts.values()) > SIZE), begun + first)
    return out


def all_packets(owner: Owner, began: float, phases: tuple, s: int) -> None:
    got = {}
    end = time.time() + s
    while time.time() < end:
        got = packets(owner, began)
        if all(got.get(p, ())[:2] == (hits[p], hits[p]) for p in phases):
            break
        time.sleep(15)
    for p in phases:
        n, whole, begun = got.get(p, (0, 0, 0))
        print(f"      {p}: of {hits[p]} connections, {n} have the packet with their request on the server, {whole} their whole answer, {begun} their first packet", flush=True)
        check(f"The packets of the connections made {SAYS[p]} are on the server", hits[p] > 0 and (n, whole) == (hits[p], hits[p]), f"made {hits[p]}, with their request {n}, with their whole answer {whole}")
        check(f"  from the very first one ({p})", hits[p] > 0 and begun == hits[p], f"made {hits[p]}, with the packet that opens a connection {begun}")


def about_packets() -> None:
    """What the app says about its waiting packets, what it asked the server for, and how often the server said what."""
    server_page()
    sh("input swipe 540 1700 540 900 300")
    time.sleep(1)
    print("      the app's page: " + " | ".join(words().splitlines())[:900], flush=True)
    asked = Counter()
    for x in compose("logs", "--no-color", "ingest").splitlines():
        if m := re.search(r'"((?:GET|POST|PUT|WebSocket) /\S+?)(?: HTTP/1.1)?" (\S+)', x):
            asked[re.sub(r"[0-9a-f]{8}-[0-9a-f-]{27}", "RUN", m[1]) + " " + m[2]] += 1
    print("      asked of the server: " + ", ".join(f"{n} x {x}" for x, n in asked.most_common()), flush=True)
    print("      the app's own log: " + "\n      ".join(x[:400] for x in adb("logcat", "-d", "-v", "time", "-s", "Backchatter:V").splitlines()[:25]), flush=True)
    sh(f"am start -n {t.APP}/.MainActivity")


def routes(since: str) -> dict[str, int]:
    rows = sql(f"SELECT route||' '||count(*) FROM batches WHERE stored>0 AND received>'{since}' GROUP BY route")
    return {a: int(b) for a, b in (x.split() for x in rows.splitlines())}


def server_page() -> None:
    """Opens Settings, Your server."""
    t.home([])
    t.tap("Tools", 3)
    sh("input swipe 540 700 540 2000 100; input swipe 540 700 540 2000 100")
    time.sleep(1)
    if not (t.find("Settings") and t.find("Your server")):
        print("      no way to the server's page: " + words()[:300].replace("\n", " | "), flush=True)
    time.sleep(2)


def exactly(what: str) -> bool:
    spot = next(((x, y) for w, x, y in t.screen() if what in w.split("\n") and "\n" not in w), None)
    if spot:
        sh(f"input tap {spot[0]} {spot[1]}")
    return bool(spot)


def trust(ca: Path) -> None:
    """Does what the owner does in Android's settings under Install a certificate, CA certificate: the server's root.crt joins
    the certificates a person added. Those screens ask for a screen lock and differ between versions, so this writes the file."""
    old = subprocess.run(["openssl", "x509", "-in", str(ca), "-noout", "-subject_hash_old"], capture_output=True, text=True, check=True).stdout.strip()
    adb("root")
    time.sleep(3)
    adb("wait-for-device")
    adb("push", str(ca), "/data/local/tmp/ca.crt")
    d = "/data/misc/user/0/cacerts-added"
    print("      " + sh(f"mkdir -p {d} && cp /data/local/tmp/ca.crt {d}/{old}.0 && chown -R system:system {d} && chmod 755 {d} && chmod 644 {d}/{old}.0 && restorecon -R {d}; ls -lZ {d}").strip(), flush=True)


def reachable() -> bool:
    """The phone finds the names. Normally through the machine's own resolver, which knows /etc/hosts."""
    def finds() -> bool:
        return HOME in sh(f"ping -c 1 -W 2 {NAME}") and SHOP in sh("ping -c 1 -W 2 home.shop.test")

    if wait(finds, 20):
        return True
    print("      The phone doesn't get the test's names from the machine, so it gets them in its own hosts file", flush=True)
    adb("root")
    time.sleep(3)
    adb("wait-for-device")
    lines = "127.0.0.1 localhost\\n::1 ip6-localhost\\n" + f"{HOME} {NAME}\\n" + "".join(f"{SHOP} {p}.shop.test\\n" for p in PHASES)
    print(sh(f"printf '{lines}' > /data/local/tmp/hosts; chmod 644 /data/local/tmp/hosts; chcon u:object_r:system_file:s0 /data/local/tmp/hosts; mount -o bind /data/local/tmp/hosts /system/etc/hosts"), flush=True)
    return wait(finds, 20)


def link(owner: Owner, ca: Path) -> str | None:
    """Pairs through the app's screens, without a camera: the address, code and key are typed in."""
    server_page()
    check("The app offers to set up a server", t.press("Set up a server", lambda: "Find it" in words()), words())
    code = owner.ask("POST", "/api/devices/code").json()
    field = next(((x, y) for w, x, y in t.screen() if "[field]" in w), None)
    if not check("There is a field for typing the code", bool(field), words()):
        return None
    sh(f"input tap {field[0]} {field[1]}")
    time.sleep(2)
    text = f"{code['url']} {code['code']} {code['key']}"
    for _ in range(4):  # an emulator now and then loses letters that are typed fast
        for i in range(0, len(text), 12):
            t.say(text[i:i + 12])
            time.sleep(0.4)
        time.sleep(2)
        if any(w.startswith(text) for w in words().splitlines()):
            break
        print("      the emulator lost letters, so the code is typed again", flush=True)
        sh("input keyevent 123; input keyevent " + "67 " * 60 + "; input keyevent " + "67 " * 60)
    # First without the server's certificate on the phone. The app has to refuse, and nothing may reach the server.
    check("A server with an unknown certificate is refused, and the app says why", t.press("Pair", lambda: "trust the server" in words(), 8), words())
    check("  and no phone is paired", owner.get("/api/devices") == [])
    trust(ca)
    shown = lambda: re.search(r"Six digits: ((?:\d ?){6})", words())  # noqa: E731
    t.press("Pair", shown, 12)
    m = shown()
    waits = owner.get("/api/devices")
    if not check("The typed code pairs the phone", bool(m) and len(waits) == 1, words() + json.dumps(waits)):
        return None
    d = waits[0]
    check("Both show the same six digits", d["state"] == "pending" and d["digits"] == m[1].replace(" ", ""), f"{m[1]} and {d['digits']}")
    check("  and nothing was sent before they were confirmed", d["records"] == 0)
    owner.ask("PATCH", f"/api/devices/{d['id']}", {"confirm": True}).raise_for_status()
    t.press("They’re the same", lambda: "You can change this at any time." in words(), 8)
    check("The app goes on once both sides agree", "You can change this at any time." in words(), words())
    check("The link is on", t.press("Send the first copy", lambda: "On the server" in words() or "Send whole packets?" in words(), 12), words())
    asks = wait(lambda: "Send whole packets?" in words(), 20)
    check("The app asks before whole packets go to the server", asks and not sql("SELECT 1 FROM packet_runs LIMIT 1"), words())
    t.press("Send them", lambda: "On. Goes to your server" in words() or "Waiting for your go-ahead" not in words() and "Send whole packets?" not in words(), 5)
    sh("input swipe 540 1700 540 900 300")
    time.sleep(1)
    check("  and then sends them", "On. Goes to your server" in words(), words())
    return d["id"]


def record_live(owner: Owner) -> None:
    server_page()
    going = t.tap("Live forwarding", 3) and t.press("Turn on", lambda: "Turn off" in words(), 4)
    check("Live forwarding can be turned on", going, words())
    t.home([])
    t.tap("Home", 2)
    going = t.find("Record") and t.tap("New capture", 3) and t.tap("Start recording", 3)
    check("A recording starts", bool(going) and wait(lambda: owner.get("/api/devices")[0]["live"], 40), "the server sees no live copy")
    since = sql("SELECT now()")
    visit("live", 20)
    arrive(owner, "live", 30)
    time.sleep(10)
    live = sql(f"SELECT route||', '||count(*)||' messages, '||sum(stored)||' new, '||sum(duplicates)||' already there' FROM batches WHERE live AND received>'{since}' GROUP BY route")
    print("      the live copy: " + live.replace("\n", "; "), flush=True)
    check("  over the live copy", " new" in live, live)
    check("  and over the home address, which comes first", live.startswith("lan,"), live)
    check("  and the app takes the server's answers, so it sends nothing again", live.endswith(", 0 already there"), live)
    notes = lambda: " | ".join(x.strip() for x in sh(f"dumpsys notification --noredact | grep -A60 'pkg={t.APP}' | grep -E 'android.title=|android.text=|\\] \"'").splitlines())[:500]  # noqa: E731
    note = notes()
    print("      the app's notification: " + note, flush=True)
    check("The notification says that it records", "Recording" in note, note)
    t.home([])
    t.tap("Home", 2)
    t.find("Open recording")
    time.sleep(2)
    if not exactly("Stop"):
        sh("input tap 975 2263")  # the clock on this page can keep its texts from being read. Stop is the last button at the bottom
    ended = lambda: [s for s in owner.get("/api/sessions") if s["body"].get("end")]  # noqa: E731
    good = check("The finished recording is on the server with its connections", wait(ended, 150) and ended()[0]["flows"] >= hits["live"], json.dumps(owner.get("/api/sessions"))[:500])
    if not good:
        print("      the screen: " + words()[:600].replace("\n", " | ") + "\n      the notification: " + notes(), flush=True)


def sign_in(owner: Owner, ca: Path) -> None:
    """A second browser, which the owner lets in on the phone."""
    server_page()
    new = Owner(ca, owner.key)
    o = new.ask("POST", "/api/auth/login/begin").json()
    a = new.ask("POST", "/api/auth/login/finish", {"ticket": o["ticket"], "credential": new.key.get(o["options"]), "days": 1}).json()
    check("A new browser has to wait for the phone", a.get("signed_in") is False and not new.get("/api/auth/state")["signed_in"], str(a.get("signed_in")))
    asks = wait(lambda: "Is this you signing in?" in words(), 30)
    tapped = asks and exactly(str(a["number"]))
    check("The app asks, with the number the browser shows", tapped, words())
    check("Picking it signs the browser in", tapped and wait(lambda: new.get(f"/api/auth/approval/{a['approval']}")["state"] == "approved", 20) and new.get("/api/auth/state")["signed_in"])


def faults(since: str) -> str:
    """What the server's own programs complained about."""
    log = compose("logs", "--no-color", "--since", since, "api", "ingest", "worker")
    return "\n".join(x for x in log.splitlines() if re.search(r"Traceback|\bERROR\b|\bCRITICAL\b|Error:|Exception", x))


def utc() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def ready() -> None:
    """Opens the app as on a phone that just got it, and turns watching on."""
    adb("logcat", "-c")
    sh("settings put global window_animation_scale 0; settings put global transition_animation_scale 0")
    sh(f"appops set {t.APP} ACTIVATE_VPN allow; appops set {t.APP} GET_USAGE_STATS allow; pm grant {t.APP} android.permission.POST_NOTIFICATIONS; dumpsys deviceidle whitelist +{t.APP}")
    sh(f"am start -W -n {t.APP}/.MainActivity", t=120)
    time.sleep(10)
    t.press("Turn on", t.watching)
    check("The app watches", wait(t.watching), words() + t.crashes())
    t.tap("Start", 2) or t.tap("Skip all", 2)


def run(ca: Path) -> None:
    owner, start = Owner(ca), utc()
    code = re.findall(r"Setup code: (\S+)", compose("logs", "--no-color", "api"))
    check("The server gets its owner", bool(code) and owner.set_up(code[-1]))
    r = owner.ask("PUT", "/api/auth/lan", {"address": f"{HOME}:3333"})
    check("  and its address at home", r.status_code == 200, r.text)
    if not check("The phone can find the server and the test's site", reachable(), sh(f"ping -c 1 {NAME}; ping -c 1 home.shop.test")):
        return
    ready()
    visit("before", 6)
    check("Other apps stay online while it watches", hits["before"] >= 6, adb("logcat", "-d", "-s", "Probe:W")[-600:])
    device = link(owner, ca)
    if not device:
        return
    arrive(owner, "before", 90)
    check("The phone's apps are on the server", any(a["pkg"] == t.PROBE and a["name"] == "Probe" for a in owner.get("/api/apps")), json.dumps(owner.get("/api/apps"))[:400])

    # Everything works. The home address comes first.
    time.sleep(10)  # the app looks every 5 seconds whether it should keep packets
    began, since = time.time(), sql("SELECT now()")
    visit("home", 20)
    arrive(owner, "home", 150)
    check("  and came over the home address", set(routes(since)) == {"lan"}, str(routes(since)))
    all_packets(owner, began, ("home",), 60)
    about_packets()

    # The home address is gone, the domain is not.
    compose("stop", "caddy")
    since = sql("SELECT now()")
    visit("domain", 20)
    arrive(owner, "domain", 200)
    check("  and came over the domain", "lab" in routes(since), str(routes(since)))
    all_packets(owner, began, ("domain",), 120)
    compose("up", "-d", "--wait", "caddy")
    check("No fault in the server's log so far", not faults(start), faults(start))

    # The server goes away in the middle of traffic, first the part that phones talk to, without a goodbye.
    visit("cut", 40, stay=False)
    wait(lambda: hits["cut"] >= 12, 30)
    compose("kill", "ingest")
    compose("stop")
    check("The server is off", not compose("ps", "-q").strip(), compose("ps"))
    wait(lambda: hits["cut"] >= 40, 60)
    time.sleep(3)
    visit("down", 30)
    check("Other apps stay online while the server is off", hits["cut"] >= 40 and hits["down"] >= 30, str(dict(hits)))
    sh(f"am start -n {t.APP}/.MainActivity")
    time.sleep(3)
    server_page()
    told = wait(lambda: "Can’t send right now" in words(), 150)
    w = words()
    check("The app says that it can't send, and that entries wait", told and bool(re.search(r"(?:entry waits|entries wait) on this phone", w)), w)
    print("      it says: " + " | ".join(x for x in w.splitlines() if "send" in x or "wait" in x)[:300], flush=True)
    time.sleep(6)
    sh(f"am force-stop {t.APP}")
    sh(f"am start -W -n {t.APP}/.MainActivity", t=120)
    check("Watching goes on after the app was stopped and opened again", wait(t.watching, 30), words())
    time.sleep(8)
    visit("reopened", 15)

    # It comes back, and nobody touches the phone.
    print("      " + compose("up", "-d", "--wait", "--wait-timeout", "180")[-200:].replace("\n", " | "), flush=True)
    back = utc()
    for p in ("cut", "down", "reopened"):
        arrive(owner, p, 720)
    all_packets(owner, began, ("home", "domain", "cut", "down", "reopened"), 240)
    visit("after", 10)
    arrive(owner, "after", 150)
    runs = sql("SELECT got FROM packet_runs").splitlines()
    print(f"      packet messages of each run: {runs}, dropped by the phone: {sql('SELECT coalesce(sum(lost),0) FROM packet_gaps')}", flush=True)
    check("No message of the packets is missing between two others", bool(runs) and all(re.fullmatch(r"\{\[1,\d+\)\}", x) for x in runs), str(runs))
    check("The phone dropped no packet", runs and sql("SELECT coalesce(sum(lost),0) FROM packet_gaps") == "0")
    left = sql(f"SELECT r.host, count(*) FROM records r WHERE r.kind='flow' AND r.app='{t.PROBE}' AND r.host<>'before.shop.test' AND NOT EXISTS (SELECT 1 FROM packet_flows f WHERE f.record=r.id) GROUP BY 1")
    check("Each connection opens with its own packets", not left, left)
    server_page()
    check("The app says that everything was sent", wait(lambda: "Up to date" in words(), 120), words())

    record_live(owner)
    sign_in(owner, ca)

    for p in ("before", "home", "domain", "cut", "down", "reopened", "after", "live"):
        if (n := len(owner.flows(p))) > hits[p]:
            check(f"Nothing is there twice ({p})", False, f"made {hits[p]}, there {n}")
    refused = sql("SELECT kind, reason, count(*) FROM refusals GROUP BY 1,2") + "".join(f" {d['refusals']}" for d in owner.get("/api/devices") if d["refusals"])
    check("The server refused nothing the app sent", not refused, refused)
    print("      on the server: " + sql("SELECT string_agg(kind||' '||n, ', ') FROM (SELECT kind, count(*) AS n FROM records GROUP BY 1 ORDER BY 1) x"), flush=True)
    print("      batches: " + sql("SELECT string_agg(route||(CASE WHEN live THEN ' live ' ELSE ' ' END)||n||', '||d||' already there', '; ') FROM (SELECT route, live, count(*) AS n, sum(duplicates) AS d FROM batches GROUP BY 1,2) x"), flush=True)

    # The owner removes the phone.
    server_page()
    owner.prove()
    owner.ask("DELETE", f"/api/devices/{device}").raise_for_status()
    check("The app notices that the server removed it", wait(lambda: "Your server removed this phone" in words(), 60), words())
    visit("removed", 5)
    time.sleep(75)
    check("  and sends nothing more", hits["removed"] >= 5 and not owner.flows("removed"))
    check("No fault in the server's log since it came back", not faults(back), faults(back))
    check("The app didn't crash or freeze", not t.crashes(), t.crashes())


def main() -> int:
    t.OUT.mkdir(parents=True, exist_ok=True)
    threading.Thread(target=ThreadingHTTPServer((SHOP, PORT), Shop).serve_forever, daemon=True).start()
    ca = t.OUT / "ca.crt"
    wait(lambda: compose("cp", "lab:/data/caddy/pki/authorities/local/root.crt", str(ca)) and ca.exists(), 30)
    try:
        if t.ready():
            run(ca)
    except Exception as e:
        check("The test ran to its end", False, repr(e))
    if t.failed:
        print("      taps: " + "; ".join(t.taps[-8:]))
        print("      the screen: " + words()[:800].replace("\n", " | "))
        mine = adb("logcat", "-d", "-v", "time", "--pid", t.pid() or "1", t=90).splitlines()
        print("      " + "\n      ".join(x[:240] for x in mine[-40:]), flush=True)
        print(compose("ps"), compose("logs", "--no-color", "--tail", "40", "ingest", "lab", "caddy")[-6000:], flush=True)
        print("      batches: " + sql("SELECT received, route, live, stored, duplicates, refused FROM batches ORDER BY received DESC LIMIT 15"), flush=True)
    print(f"\n{len(t.done)} ok, {len(t.failed)} failed" + "".join(f"\n  FAIL  {x}" for x in t.failed))
    return bool(t.failed)


if __name__ == "__main__":
    try:
        sys.exit(main())
    finally:
        t.tidy()
