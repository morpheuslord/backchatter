"""End-to-end test: the real protocol code in the simulator, over a serial port,
against an independent Python client."""
import json
import pathlib
import queue
import struct
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent.parent / "tools"))
import bcctl

SIM = sys.argv[1]


class Sim:
    def __init__(self, *args):
        self.proc = subprocess.Popen([SIM, "--fast", *args], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
        self.board = bcctl.Board(self.proc.stdout.readline().strip())
        self.hello = self.board.connect()

    def __enter__(self):
        return self.board

    def __exit__(self, *exc):
        crashed = self.proc.poll()
        self.board.close()
        self.proc.kill()
        assert crashed is None, f"simulator crashed: {crashed}"


def until(board, match, timeout=6):
    """Collects everything up to and including the first event that matches."""
    got, end = [], time.monotonic() + timeout
    while time.monotonic() < end:
        try:
            got.append(board.inbox.get(timeout=0.2))
        except queue.Empty:
            continue
        if got[-1][0] == bcctl.EVENT and match(got[-1][1]):
            return got
    raise AssertionError(f"never arrived; last: {got[-3:]}")


def events(got, name):
    return [b for k, b in got if k == bcctl.EVENT and b["ev"] == name]


def ok(reply):
    assert reply["ok"], reply
    return reply


def test_wifi():
    with Sim() as b:
        ok(b.command("lab.open", seconds=600))
        job = ok(b.command("wifi.survey", channels=[1, 6, 11], dwell_ms=300))["job"]
        seen = {}
        for e in events(until(b, lambda e: e["ev"] == "progress" and e["step"] == 3 and len(e) and e["kept"] > 60), "wifi.ap"):
            seen[e["bssid"]] = e
        assert {e["ssid"] for e in seen.values()} == {"Homelab", "Homelab-IoT", "Neighbour 4B", "Cafe Guest", ""}, seen
        assert seen["02:00:00:aa:00:01"]["security"] == "wpa3" and seen["02:00:00:dd:00:01"]["hidden"]
        ok(b.command("job.stop"))
        end = events(until(b, lambda e: e["ev"] == "job"), "job")[0]
        assert end["result"] == "stopped" and end["id"] == job

        ok(b.command("wifi.capture", bssid="02:00:00:aa:00:01", channel=6))
        got = until(b, lambda e: e["ev"] == "progress" and e["kept"] > 200)
        packets = [bcctl.parse_packet(p) for k, p in got if k == bcctl.PACKET]
        target = bytes.fromhex("020000aa0001")
        assert len(packets) > 100 and all(target in p["data"][:22] for p in packets)
        ok(b.command("lab.close"))
        assert events(until(b, lambda e: e["ev"] == "job"), "job")[0]["result"] == "lab_closed"
        assert b.command("wifi.survey")["err"] == "lab_closed"
        assert b.bad == 0 and b.gaps == 0, (b.bad, b.gaps)

        path = pathlib.Path(tempfile.mkdtemp(), "packets.pcap")
        pcap = bcctl.Pcap(path)
        for p in packets:
            pcap.add(p)
        pcap.close()
        raw = pathlib.Path(path).read_bytes()
        pathlib.Path(path).unlink()
        assert struct.unpack_from("<I", raw, 20)[0] == 105
        at = 24
        for p in packets:
            n = struct.unpack_from("<I", raw, at + 8)[0]
            assert raw[at + 16 : at + 16 + n] == p["data"]
            at += 16 + n
        assert at == len(raw)


def test_zigbee():
    with Sim() as b:
        ok(b.command("lab.open", seconds=600))
        ok(b.command("zigbee.survey", channels=[15, 25], dwell_ms=1000))
        found = {e["pan"] for e in events(until(b, lambda e: e["ev"] == "progress" and e["kept"] > 150), "zigbee.pan")}
        assert found == {"0x1a62", "0x0b3d", "0x6f21"}, found
        ok(b.command("job.stop"))
        until(b, lambda e: e["ev"] == "job")
        ok(b.command("zigbee.capture", pan="0x1a62", channel=15))
        got = until(b, lambda e: e["ev"] == "progress" and e["kept"] > 50)
        packets = [bcctl.parse_packet(p) for k, p in got if k == bcctl.PACKET]
        assert packets and all(p["source"] == 2 and p["data"][3:5] == b"\x62\x1a" for p in packets)


def ends(board, timeout=6):
    got = until(board, lambda e: e["ev"] == "job", timeout)
    return got, events(got, "job")[0]["result"]


def test_wifi_devices():
    with Sim() as b:
        ok(b.command("lab.open", seconds=600))
        ok(b.command("wifi.devices", channels=[6], dwell_ms=300))
        got = until(b, lambda e: e["ev"] == "progress" and e["kept"] > 400)
        seen = {e["address"]: e for e in events(got, "wifi.device")}
        assert set(seen) == {"02:00:00:11:00:00", "02:00:00:11:00:01", "02:00:00:11:00:02", "da:00:00:22:00:07"}, seen
        assert seen["02:00:00:11:00:00"]["bssid"].startswith("02:00:00:aa") and seen["02:00:00:11:00:00"]["rssi"] is None
        phone = [e for e in events(got, "wifi.device") if e["address"] == "da:00:00:22:00:07"]
        assert all(e["random"] and e["bssid"] is None and -70 < e["rssi"] < -55 for e in phone)
        assert {e["asks_for"] for e in phone} == {"Old office", None}
        assert events(got, "wifi.ap")


def test_wifi_monitor():
    with Sim() as b:
        ok(b.command("lab.open", seconds=600))
        ok(b.command("wifi.monitor", channel=6, kinds=["data", "ctrl"]))
        got = until(b, lambda e: e["ev"] == "progress" and e["kept"] > 200)
        kinds = {bcctl.parse_packet(p)["data"][0] for k, p in got if k == bcctl.PACKET}
        assert kinds == {0x08, 0xD4}, kinds
        ok(b.command("job.stop"))
        assert ends(b)[1] == "stopped"
        ok(b.command("wifi.monitor", channels=[1, 6, 11], dwell_ms=300))
        got = until(b, lambda e: e["ev"] == "progress" and e["step"] == 3)
        assert {bcctl.parse_packet(p)["channel"] for k, p in got if k == bcctl.PACKET} == {1, 6, 11}


def test_wifi_send():
    with Sim() as b:
        ok(b.command("lab.open", seconds=600))
        ok(b.command("wifi.send", kind="probe", channel=6, count=5, every_ms=50))
        got, result = ends(b)
        assert result == "done" and events(got, "progress")[-1]["sent"] == 5
        packets = [bcctl.parse_packet(p) for k, p in got if k == bcctl.PACKET]
        sent = [p for p in packets if p["flags"] & 2]
        assert len(sent) == 5 and len([p for p in packets if p["data"][0] == 0x50]) == 10
        own = sent[0]["data"][10:16]
        frame = bytes.fromhex("0801ffff020000aa0001" + "020000aa0001" + "020000aa0001" + "0000") + b"hello"
        ok(b.command("wifi.send", kind="raw", channel=6, target="02:00:00:aa:00:01", frame=frame.hex()))
        got, result = ends(b)
        sent = [p for p in (bcctl.parse_packet(p) for k, p in got if k == bcctl.PACKET) if p["flags"] & 2]
        # It went out under the board's own address, not the one that was asked for.
        assert result == "done" and sent[0]["data"][10:16] == own and sent[0]["data"][24:] == b"hello"
        no = b.command("wifi.send", kind="raw", channel=6, target="02:00:00:aa:00:01", frame=(b"\xa0" + frame[1:]).hex())
        assert no["err"] == "refused", no


def test_ble():
    with Sim() as b:
        ok(b.command("lab.open", seconds=600))
        ok(b.command("ble.scan", active=True))
        got = events(until(b, lambda e: e["ev"] == "progress" and e["kept"] > 60), "ble.device")
        names = {(e["address"], e["name"]) for e in got if e["name"]}
        assert names == {("c1:00:00:00:00:01", "Lab band1"), ("02:00:00:00:00:03", "Thermo1")}, names
        assert any(e["company"] == "0xffff" for e in got) and any(e["services"] == ["180f"] for e in got)
        ok(b.command("job.stop"))
        ends(b)
        ok(b.command("ble.read", address="c1:00:00:00:00:01", addr_type="random"))
        got, result = ends(b)
        tree = events(got, "ble.gatt")
        assert result == "done" and tree[0]["what"] == "connected" and tree[-1]["what"] == "disconnected"
        assert bytes.fromhex(next(e for e in tree if e["what"] == "value")["data"]) == b"Lab band1"
        assert any(e.get("uuid") == "6e400002-b5a3-f393-e0a9-e50e24dcca9e" and e.get("can") == ["read", "write"] for e in tree), tree
        ok(b.command("ble.read", address="c9:00:00:00:00:09", addr_type="random"))
        assert ends(b)[1] == "failed"
        ok(b.command("ble.advertise", name="Backchatter"))
        ok(b.command("job.stop"))
        assert ends(b)[1] == "stopped"


def test_rfid():
    with Sim() as b:
        assert b.command("hello")["parts"] == {"rfid": "0x92", "display": "ssd1306"}
        ok(b.command("lab.open", seconds=600))
        ok(b.command("rfid.read", keys=["112233445566"]))
        got, result = ends(b, 20)
        tag, blocks = events(got, "rfid.tag")[0], {e["block"]: e for e in events(got, "rfid.block")}
        assert result == "done" and tag["type"] == "mifare-1k" and tag["uid"] == "dead1001"
        assert len(blocks) == 64 and bytes.fromhex(blocks[1]["data"]) == b"Door test card 1" and blocks[20]["key"] == "112233445566"
        ok(b.command("rfid.write", uid=tag["uid"], blocks=[{"block": 1, "data": b"Written by test!".hex()}]))
        got, result = ends(b, 20)
        assert result == "done" and events(got, "rfid.wrote")[0]["block"] == 1
        ok(b.command("rfid.write", uid="01020304", blocks=[{"block": 1, "data": "00" * 16}]))
        assert events(until(b, lambda e: e["ev"] == "rfid.tag"), "rfid.tag")[0]["other"] is True
        ok(b.command("job.stop"))
        assert ends(b)[1] == "stopped"
    with Sim("--tag", "ntag") as b:
        ok(b.command("lab.open", seconds=600))
        ok(b.command("rfid.scan"))
        assert events(until(b, lambda e: e["ev"] == "rfid.tag"), "rfid.tag")[0]["type"] == "ntag213"
    with Sim("--no-rfid", "--no-display") as b:
        assert b.command("hello")["parts"] == {"rfid": None, "display": None}
        ok(b.command("lab.open", seconds=600))
        ok(b.command("rfid.read"))
        assert ends(b)[1] == "no_reader"
        ok(b.command("wifi.survey"))  # the rest carries on


def test_sdr():
    with Sim() as b:
        ok(b.command("lab.open", seconds=600))
        ok(b.command("sdr.spectrum", center_hz=2440000000, bins=512, count=4))
        got, result = ends(b)
        shots = [bcctl.parse_samples(p) for k, p in got if k == bcctl.SAMPLES]
        assert result == "done" and len(shots) == 4
        for s in shots:
            peak = min(range(512), key=s["data"].__getitem__)
            assert abs(s["center_hz"] + (peak - 256) * s["rate_hz"] / 512 - 2426e6) < s["rate_hz"] / 512, bcctl.sketch(s)
        ok(b.command("sdr.capture", center_hz=2426000000, rate_hz=16000000, samples=16380, count=2))
        got, result = ends(b)
        shots = [bcctl.parse_samples(p) for k, p in got if k == bcctl.SAMPLES]
        assert result == "done" and sum(s["count"] for s in shots) == 2 * 16380
        iq = struct.unpack("<8h", shots[0]["data"][:16])
        assert all(90 < i < 110 and abs(q) < 10 for i, q in zip(iq[::2], iq[1::2])), iq
        assert b.gaps == 0


def test_usb():
    for host, want in (("allow", "accepted"), ("block", "refused"), ("none", "no_host")):
        with Sim("--host", host) as b:
            ok(b.command("lab.open", seconds=600))
            assert b.command("usb.test", **{"as": "keyboard", "port": "usb-c"})["err"] == "bad_request"
            ok(b.command("usb.test", **{"as": "keyboard", **({"port": "pins"} if host == "block" else {})}))
            phases, end = [], time.monotonic() + 8
            while want not in phases:
                assert time.monotonic() < end, phases
                b.command("ping")
                try:
                    k, e = b.inbox.get(timeout=0.2)
                except queue.Empty:
                    continue
                if k == bcctl.EVENT and e["ev"] == "usb":
                    phases.append(e["phase"])
                    assert e["port"] == ("pins" if host == "block" else "socket")
            assert phases == ["waiting"] + (["reading"] if host != "none" else []) + [want], phases
            typed = b.command("usb.type")
            assert typed["ok"] == (host == "allow")


def test_phone_gone():
    with Sim() as b:
        ok(b.command("lab.open", seconds=600))
        ok(b.command("wifi.survey"))
        assert events(until(b, lambda e: e["ev"] == "job"), "job")[0]["result"] == "phone_gone"
        last = events(until(b, lambda e: e["ev"] == "status"), "status")[0]
        assert last["lab"]["open"] is False


def test_radio_update():
    with Sim("--radio", "outdated") as b:
        ok(b.command("lab.open", seconds=600))
        assert b.command("wifi.survey")["err"] == "radio_outdated"
        ok(b.command("radio.update"))
        got = until(b, lambda e: e["ev"] == "status" and e["radio"]["state"] == "ready", 10)
        assert events(got, "hello") and events(got, "radio.update")[-1]["phase"] == "restarting"
        assert b.command("hello")["radio"]["state"] == "ready"
    with Sim("--radio", "offline") as b:
        ok(b.command("lab.open", seconds=600))
        assert b.command("wifi.survey")["err"] == "radio_offline"


def test_bcctl_radio_update():
    # Opening the port restarts the board, so its first messages are a hello and
    # an outdated radio. They must not be taken for the end of the update.
    sim = subprocess.Popen([SIM, "--fast", "--reset", "--radio", "outdated"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    try:
        run = subprocess.run([sys.executable, bcctl.__file__, sim.stdout.readline().strip(), "radio.update"],
                             capture_output=True, text=True, timeout=30)
    finally:
        sim.kill()
    assert '"phase": "restarting"' in run.stdout and "The radio update worked." in run.stdout, run.stdout + run.stderr


def test_noise():
    with Sim() as b:
        b.serial.write(b"\xff" * 9000 + b"\0" + b"hello\0\0\0" + bcctl.encode(1, 0, b"{not json") + bcctl.encode(9, 0, b"?"))
        assert ok(b.command("hello"))["simulated"] is True


for name, test in list(globals().items()):
    if name.startswith("test_"):
        start = time.monotonic()
        test()
        print(f"{name}: passed in {time.monotonic() - start:.1f} s")
