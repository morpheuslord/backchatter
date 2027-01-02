#!/usr/bin/env python3
"""Drive the aux board (or the simulator) from a computer.

  bcctl.py PORT hello
  bcctl.py PORT wifi.survey channels=[1,6,11] --for 20
  bcctl.py PORT wifi.capture bssid=02:00:00:aa:00:01 channel=6 --for 30 --pcap home.pcap
  bcctl.py PORT wifi.devices --for 30
  bcctl.py PORT wifi.monitor channel=6 --pcap all.pcap
  bcctl.py PORT wifi.send kind=probe channel=6 --pcap answers.pcap
  bcctl.py PORT ble.scan active=true
  bcctl.py PORT ble.read address=c1:00:00:00:00:01 addr_type=random
  bcctl.py PORT rfid.read --tag card.json
  bcctl.py PORT sdr.spectrum center_hz=2440000000
  bcctl.py PORT sdr.capture center_hz=2440000000 rate_hz=16000000 samples=16380 --iq take.cs16
  bcctl.py PORT usb.test as=keyboard --for 15
  bcctl.py PORT radio.update
  bcctl.py PORT log --for 40          what the board says about itself, to find a fault

Needs pyserial. See ../PROTOCOL.md for every command.
"""
import argparse
import json
import queue
import re
import struct
import sys
import threading
import time
import zlib

import serial

CMD, REPLY, EVENT, PACKET, SAMPLES, LOG = 0x01, 0x02, 0x03, 0x10, 0x11, 0x7F
SPECTRUM, IQ16 = 1, 2
NO_LAB = {"hello", "ping", "status", "link.baud", "lab.open", "lab.close", "job.stop", "radio.update", "display.chip"}
PCAP_LINK = {1: 105, 2: 230}


def cobs_encode(data):
    out, block = bytearray(), bytearray()
    for byte in data:
        if len(block) == 254:
            out += b"\xff" + block
            block.clear()
        if byte:
            block.append(byte)
        else:
            out += bytes([len(block) + 1]) + block
            block.clear()
    return bytes(out + bytes([len(block) + 1]) + block)


def cobs_decode(data):
    out, at = bytearray(), 0
    while at < len(data):
        code = data[at]
        if code == 0 or at + code > len(data):
            raise ValueError("bad COBS")
        out += data[at + 1 : at + code]
        at += code
        if code != 0xFF and at < len(data):
            out.append(0)
    return bytes(out)


def encode(kind, seq, payload):
    body = struct.pack("<BBH", 1, kind, seq & 0xFFFF) + payload
    return cobs_encode(body + struct.pack("<I", zlib.crc32(body))) + b"\0"


def decode(wire):
    raw = cobs_decode(wire)
    if len(raw) < 8 or raw[0] != 1 or zlib.crc32(raw[:-4]) != struct.unpack("<I", raw[-4:])[0]:
        raise ValueError("bad frame")
    return raw[1], struct.unpack_from("<H", raw, 2)[0], raw[4:-4]


class Board:
    """One connection. Replies come from command(); everything else is in `inbox`."""

    def __init__(self, port):
        self.serial = serial.Serial(port, 921600, timeout=0.1)
        self.inbox = queue.Queue()
        self.replies = queue.Queue()
        self.bad = self.gaps = 0
        self.next_id = self.seq = 0
        self.lock = threading.Lock()
        self.alive = True
        threading.Thread(target=self._read, daemon=True).start()

    def _read(self):
        pending, last = bytearray(), None
        while self.alive:
            try:
                pending += self.serial.read(self.serial.in_waiting or 1)
            except (serial.SerialException, OSError, TypeError):
                return
            *frames, rest = pending.split(b"\0")
            pending = bytearray(rest)
            for wire in filter(None, frames):
                try:
                    kind, seq, payload = decode(wire)
                except ValueError:
                    self.bad += 1
                    continue
                if last is not None and seq != (last + 1) & 0xFFFF:
                    self.gaps += 1
                last = seq
                if kind == REPLY:
                    self.replies.put(json.loads(payload))
                elif kind == EVENT:
                    self.inbox.put((EVENT, json.loads(payload)))
                else:
                    self.inbox.put((kind, payload))

    def command(self, op, timeout=3, **params):
        with self.lock:
            self.next_id += 1
            text = json.dumps({"id": self.next_id, "op": op, **params}).encode()
            self.serial.write(encode(CMD, self.seq, text))
            self.seq += 1
            until = time.monotonic() + timeout
            while True:
                reply = self.replies.get(timeout=max(0.01, until - time.monotonic()))
                if reply["id"] == self.next_id:
                    return reply

    def connect(self, tries=10):
        """Opening the port can reset the board, so ask until it answers."""
        for _ in range(tries):
            try:
                return self.command("hello", timeout=1)
            except queue.Empty:
                pass
        raise SystemExit("The board did not answer. " + self.why_silent())

    def why_silent(self):
        """The chip's own start-up text tells a restart loop from a wrong port."""
        self.alive = False
        time.sleep(0.3)
        self.serial.baudrate = 115200
        text, until = b"", time.monotonic() + 12
        while time.monotonic() < until and not (found := re.search(rb"ESP-ROM:esp32p4-eco(\d+)", text)):
            text += self.serial.read(256)
        if not found:
            return "Is this the right port?"
        fits = "rev3" if int(found[1]) >= 5 else "rev1" # chip version 3.0 is eco5
        return f"It keeps restarting. This chip needs the file that ends in {fits}.bin, so check that you wrote that one."

    def close(self):
        self.alive = False
        self.serial.close()


def parse_packet(payload):
    source, channel, rssi, flags, t_us, orig, length = struct.unpack_from("<BBbBQHH", payload)
    data = payload[16:]
    if len(data) != length:
        raise ValueError("bad packet")
    return dict(source=source, channel=channel, rssi=rssi, flags=flags, t_us=t_us, orig=orig, data=data)


def parse_samples(payload):
    names = "source format flags seq t_us center_hz rate_hz total offset count".split()
    p = dict(zip(names, struct.unpack_from("<BBHIQQIIII", payload)), data=payload[40:])
    if len(p["data"]) != p["count"] * {SPECTRUM: 1, IQ16: 4}[p["format"]]:
        raise ValueError("bad samples")
    return p


def sketch(p, width=64):
    """One line of text for a spectrum: strong signals are dark."""
    cells = [min(p["data"][i * p["count"] // width : (i + 1) * p["count"] // width]) for i in range(width)]
    peak = min(range(p["count"]), key=p["data"].__getitem__)
    at = p["center_hz"] + (peak - p["count"] // 2) * p["rate_hz"] / p["count"]
    line = "".join(" .:-=+*#%@"[max(0, min(9, (190 - c) // 14))] for c in cells)
    return f"|{line}| peak {at / 1e6:.2f} MHz at {-p['data'][peak] / 2:.1f} dB{' CLIPPED' if p['flags'] & 1 else ''}"


class Pcap:
    def __init__(self, path):
        self.path, self.file, self.count = path, None, 0

    def add(self, p):
        if not self.file:
            self.file = open(self.path, "wb")
            self.file.write(struct.pack("<IHHiIII", 0xA1B2C3D4, 2, 4, 0, 0, 65535, PCAP_LINK[p["source"]]))
            self.zero = time.time() - p["t_us"] / 1e6
        t = self.zero + p["t_us"] / 1e6
        self.file.write(struct.pack("<IIII", int(t), int(t % 1 * 1e6), len(p["data"]), p["orig"]) + p["data"])
        self.count += 1

    def close(self):
        if self.file:
            self.file.close()


def drain(board):
    """Shows what came in so far, so that it isn't taken for an answer to the next command."""
    while True:
        try:
            kind, body = board.inbox.get_nowait()
        except queue.Empty:
            return
        if kind == EVENT:
            print(json.dumps(body))
        elif kind == LOG:
            print(body.decode(errors="replace").rstrip(), file=sys.stderr)


def watch(board, seconds):
    """Shows what the board says about itself. Nothing is started."""
    until = time.monotonic() + seconds
    while time.monotonic() < until:
        try:
            kind, body = board.inbox.get(timeout=0.2)
        except queue.Empty:
            continue
        if kind == LOG:
            print(body.decode(errors="replace").rstrip())
        elif kind == EVENT:
            print(json.dumps(body))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("port")
    ap.add_argument("op")
    ap.add_argument("params", nargs="*", help="key=value")
    ap.add_argument("--for", dest="seconds", type=int, default=15, help="how long a job runs, up to 890 (default 15)")
    ap.add_argument("--pcap", help="save captured frames here")
    ap.add_argument("--iq", help="save raw samples here (16-bit I and Q, the cs16 format)")
    ap.add_argument("--tag", help="save what rfid.read finds here, as JSON")
    args = ap.parse_args()
    params = {}
    for item in args.params:
        key, _, value = item.partition("=")
        try:
            params[key] = value if key in ("uid", "key") else json.loads(value) # 12345678 is a uid, not a number
        except ValueError:
            params[key] = value
    seconds = min(args.seconds, 890)

    board = Board(args.port)
    hello = board.connect()
    print(json.dumps(hello))
    if args.op == "log":
        watch(board, seconds)
        return board.close()
    for _ in range(30): # opening the port can restart the board, and old radio firmware takes 15 s to recognise
        if args.op != "radio.update" or hello["radio"]["state"] != "starting":
            break
        time.sleep(1)
        hello = board.command("hello")
    drain(board) # its start-up messages, which look just like a restart after the update
    job = args.op not in NO_LAB
    if job:
        print(json.dumps(board.command("lab.open", seconds=seconds + 10)))
    reply = board.command(args.op, **params)
    print(json.dumps(reply))
    pcap = Pcap(args.pcap) if args.pcap else None
    iq = open(args.iq, "wb") if args.iq else None
    tag = {"blocks": {}}
    seen, ended = None, False
    until = time.monotonic() + (seconds if job and reply["ok"] else 300 if args.op == "radio.update" and reply["ok"] else 0)
    ping_at, asked, restarted, outcome = 0, False, False, None
    try:
        while time.monotonic() < until:
            if job and time.monotonic() >= ping_at:
                board.command("ping")
                ping_at = time.monotonic() + 3
            try:
                kind, body = board.inbox.get(timeout=0.2)
            except queue.Empty:
                continue
            if kind == EVENT:
                print(json.dumps(body))
                if body["ev"] == "rfid.tag" and body["here"]:
                    seen = body
                if body["ev"] == "rfid.tag" and body["here"] and not body.get("other"):
                    tag.update({k: body[k] for k in ("uid", "type", "atqa", "sak", "block_bytes")})
                elif body["ev"] == "rfid.block":
                    tag["blocks"][body["block"]] = {k: body[k] for k in ("data", "key", "key_type") if k in body}
                elif body["ev"] == "job":
                    ended = True
                    break
                if args.op == "radio.update":
                    if body.get("phase") == "failed":
                        outcome = "failed"
                        break
                    # The hello after the restart can get lost.
                    state = body.get("radio", {}).get("state")
                    restarted = restarted or body["ev"] == "hello" or (asked and state not in (None, "updating"))
                    asked = asked or body.get("phase") == "restarting"
                    if restarted and state in ("ready", "outdated"):
                        outcome = state
                        break
            elif kind == PACKET and pcap:
                pcap.add(parse_packet(body))
            elif kind == SAMPLES:
                p = parse_samples(body)
                if p["format"] == SPECTRUM:
                    print(sketch(p))
                elif iq:
                    iq.write(p["data"])
            elif kind == LOG:
                print(body.decode(errors="replace").rstrip(), file=sys.stderr)
    except KeyboardInterrupt:
        pass
    finally:
        if job:
            board.command("lab.close")
        board.close()
        if args.op == "radio.update" and reply["ok"]:
            print({"ready": "The radio update worked.",
                   "outdated": "The radio chip still runs its old firmware. Run radio.update again.",
                   "failed": "The radio update failed. Run radio.update again."}.get(outcome,
                  "The update was not seen to finish. Ask for hello in a minute: radio.state should be ready."))
        if args.op.startswith("rfid.") and reply["ok"]:
            if not seen:
                print("No card was seen. Lay it flat on the reader's antenna and try again.")
            elif seen.get("other"):
                print(f"Only another card was seen, uid {seen['uid']}. It was left alone.")
            elif not ended and args.op != "rfid.scan":
                print("The time was up before the job finished. Give it more with --for 30.")
        if iq:
            iq.close()
        if args.tag and "uid" in tag:
            with open(args.tag, "w") as f:
                json.dump(tag, f, indent=1)
            print(f"Saved {len(tag['blocks'])} blocks to {args.tag}")
        if pcap:
            pcap.close()
            print(f"Saved {pcap.count} frames to {args.pcap}")


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        pass
