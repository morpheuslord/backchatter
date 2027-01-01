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


def test_usb():
    for host, want in (("allow", "accepted"), ("block", "refused"), ("none", "no_host")):
        with Sim("--host", host) as b:
            ok(b.command("lab.open", seconds=600))
            ok(b.command("usb.test", **{"as": "keyboard"}))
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


def test_noise():
    with Sim() as b:
        b.serial.write(b"\xff" * 9000 + b"\0" + b"hello\0\0\0" + bcctl.encode(1, 0, b"{not json") + bcctl.encode(9, 0, b"?"))
        assert ok(b.command("hello"))["simulated"] is True


for name, test in list(globals().items()):
    if name.startswith("test_"):
        start = time.monotonic()
        test()
        print(f"{name}: passed in {time.monotonic() - start:.1f} s")
