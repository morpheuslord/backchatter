"""Reads radio recordings. Runs as its own short-lived process, because recordings hold bytes sent by strangers.

    python -m backchatter.decode summary FILE FORMAT
    python -m backchatter.decode frame FILE FORMAT INDEX
    python -m backchatter.decode edit FILE FORMAT INDEX OUT < {"field": ..., "value": ...}

Prints one JSON value. It gets no secrets in its environment and limits on time and memory.
"""

import base64
import json
import struct
import sys

MAX_FRAMES = 20_000


class Cannot(Exception):
    pass


def hx(b: bytes, sep=" ") -> str:
    return b.hex(sep) if sep else b.hex()


def mac(b: bytes) -> str:
    return b.hex(":")


def field(name, at, n, value, mean="", edit=None, length_at=None) -> dict:
    """Position and length in bytes. `edit` says how a new value is written, `length_at` which byte counts it."""
    f = {"name": name, "at": at, "n": n, "value": value, "mean": mean}
    if edit:
        f["edit"] = edit
    if length_at is not None:
        f["length_at"] = length_at
    return f


# PCAP --------------------------------------------------------------------------


def pcap(data: bytes):
    """Yields (offset of the frame, seconds, frame) and finally the link type through `.link`."""
    if len(data) < 24:
        raise Cannot("The file is too short to be a PCAP")
    magic = data[:4]
    order = {b"\xd4\xc3\xb2\xa1": "<", b"\x4d\x3c\xb2\xa1": "<", b"\xa1\xb2\xc3\xd4": ">", b"\xa1\xb2\x3c\x4d": ">"}.get(magic)
    if not order:
        raise Cannot("This is not a PCAP file")
    nano = magic in (b"\x4d\x3c\xb2\xa1", b"\xa1\xb2\x3c\x4d")
    link = struct.unpack(order + "I", data[20:24])[0] & 0xFFFF
    frames, pos = [], 24
    while pos + 16 <= len(data) and len(frames) < MAX_FRAMES:
        s, frac, cap, _ = struct.unpack(order + "IIII", data[pos:pos + 16])
        if cap > 262_144 or pos + 16 + cap > len(data):
            break
        frames.append((pos + 16, s + frac / (1e9 if nano else 1e6), data[pos + 16:pos + 16 + cap]))
        pos += 16 + cap
    return link, frames


MGMT = {0: "Association request", 1: "Association answer", 2: "Reassociation request", 3: "Reassociation answer",
        4: "Probe request", 5: "Probe answer", 8: "Beacon", 10: "Disassociation", 11: "Authentication", 12: "Deauthentication",
        13: "Action"}
CTRL = {8: "Block ack request", 9: "Block ack", 10: "PS-Poll", 11: "Ready to send", 12: "Clear to send", 13: "Acknowledgement"}
ELEMENTS = {0: "Name", 1: "Rates", 3: "Channel", 5: "Traffic map", 7: "Country", 42: "ERP", 45: "HT abilities", 48: "Security (RSN)",
            50: "More rates", 61: "HT operation", 127: "More abilities", 191: "VHT abilities", 192: "VHT operation", 221: "Vendor data",
            255: "Extension"}


def radiotap(b: bytes) -> int:
    return struct.unpack("<H", b[2:4])[0] if len(b) >= 4 else 0


def wifi_kind(b: bytes) -> tuple[str, str]:
    t, s = b[0] >> 2 & 3, b[0] >> 4
    return (("Management", MGMT.get(s, f"Type {s}")), ("Control", CTRL.get(s, f"Type {s}")),
            ("Data", "Data, no contents" if s & 4 else "Data"), ("Other", "Extension"))[t]


def wifi(b: bytes, o: int = 0) -> list[dict]:
    """802.11 fields of the frame that starts at byte o."""
    f, x = [], b[o:]
    if len(x) < 10:
        raise Cannot("The frame is cut short")
    group, kind = wifi_kind(x)
    fc = x[1]
    f.append(field("Frame type", o, 2, hx(x[:2]), f"{group}: {kind}" + (", encrypted" if fc & 0x40 else "")))
    f.append(field("Duration", o + 2, 2, struct.unpack("<H", x[2:4])[0], "Microseconds", "u16le"))
    f.append(field("To", o + 4, 6, mac(x[4:10]), "Everyone nearby" if x[4:10] == b"\xff" * 6 else "", "mac"))
    if len(x) >= 16:
        f.append(field("From", o + 10, 6, mac(x[10:16]), "", "mac"))
    if group == "Control" or len(x) < 24:
        return f
    f.append(field("Network", o + 16, 6, mac(x[16:22]), "", "mac"))
    seq = struct.unpack("<H", x[22:24])[0]
    f.append(field("Sequence", o + 22, 2, seq >> 4, f"Fragment {seq & 15}"))
    p = 24
    sub = x[0] >> 4
    if group == "Management" and not fc & 0x40:
        if sub in (8, 5) and len(x) >= 36:
            f.append(field("Time stamp", o + 24, 8, struct.unpack("<Q", x[24:32])[0], "Microseconds since the access point started"))
            iv = struct.unpack("<H", x[32:34])[0]
            f.append(field("Beacon interval", o + 32, 2, iv, f"{iv * 1.024:.1f} ms", "u16le"))
            cap = struct.unpack("<H", x[34:36])[0]
            f.append(field("Abilities", o + 34, 2, f"0x{cap:04x}", "Encryption required" if cap & 0x10 else "Open network"))
            p = 36
        elif sub in (10, 12) and len(x) >= 26:
            f.append(field("Reason", o + 24, 2, struct.unpack("<H", x[24:26])[0], "Why the device was sent away", "u16le"))
            return f
        elif sub != 4:
            return f + ([field("Contents", o + p, len(x) - p, hx(x[p:p + 64]))] if len(x) > p else [])
        while p + 2 <= len(x):
            e, n = x[p], x[p + 1]
            if p + 2 + n > len(x):
                f.append(field("Cut short", o + p, len(x) - p, hx(x[p:])))
                break
            v, name = x[p + 2:p + 2 + n], ELEMENTS.get(e, f"Element {e}")
            if e == 0:
                f.append(field("Name", o + p + 2, n, v.decode("utf-8", "replace"), "Hidden" if not n else "", "text", o + p + 1))
            elif e == 3 and n == 1:
                f.append(field("Channel", o + p + 2, 1, v[0], "", "u8"))
            else:
                f.append(field(name, o + p + 2, n, hx(v[:64]), rsn(v) if e == 48 else ""))
            p += 2 + n
    elif len(x) > p:
        f.append(field("Contents", o + p, len(x) - p, hx(x[p:p + 64]), "Encrypted, and not decrypted here" if fc & 0x40 else ""))
    return f


def rsn(v: bytes) -> str:
    try:
        n = struct.unpack("<H", v[6:8])[0]
        a = 8 + 4 * n
        m = struct.unpack("<H", v[a:a + 2])[0]
        kinds = {2: "password (WPA2)", 1: "company login", 8: "password (WPA3)", 6: "password (WPA2, SHA-256)", 18: "open, encrypted"}
        return "Signs in with " + ", ".join(kinds.get(v[a + 2 + 4 * i + 3], "another method") for i in range(m))
    except (struct.error, IndexError):
        return ""


ZTYPE = {0: "Beacon", 1: "Data", 2: "Acknowledgement", 3: "Command"}


def zigbee(b: bytes) -> list[dict]:
    """IEEE 802.15.4, with the Zigbee network header when the frame has one."""
    if len(b) < 3:
        raise Cannot("The frame is cut short")
    fc = struct.unpack("<H", b[:2])[0]
    f = [field("Frame control", 0, 2, hx(b[:2]), ZTYPE.get(fc & 7, f"Type {fc & 7}") + (", encrypted" if fc & 8 else "")
               + (", wants an acknowledgement" if fc & 0x20 else "")), field("Sequence", 2, 1, b[2], "", "u8")]
    p, dm, sm = 3, fc >> 10 & 3, fc >> 14 & 3
    for name, mode, pan in (("To", dm, dm > 0), ("From", sm, sm > 0 and not (fc & 0x40 and dm))):
        if pan and p + 2 <= len(b):
            f.append(field("Network" if name == "To" else "From network", p, 2, f"0x{int.from_bytes(b[p:p + 2], 'little'):04x}"))
            p += 2
        n = {2: 2, 3: 8}.get(mode, 0)
        if n and p + n <= len(b):
            v = int.from_bytes(b[p:p + n], "little")
            f.append(field(name, p, n, f"0x{v:0{n * 2}x}", "Everyone" if v == 0xFFFF else "The hub" if v == 0 and n == 2 else "",
                           f"hexle{n}"))
            p += n
    if fc & 7 == 1 and not fc & 8 and len(b) >= p + 8 and (b[p] >> 2 & 15) in (2, 3):
        nf = struct.unpack("<H", b[p:p + 2])[0]
        f.append(field("Zigbee control", p, 2, f"0x{nf:04x}", ("Data" if nf & 3 == 0 else "Command") + (", encrypted" if nf & 0x200 else "")))
        f.append(field("Zigbee to", p + 2, 2, f"0x{int.from_bytes(b[p + 2:p + 4], 'little'):04x}", "", "hexle2"))
        f.append(field("Zigbee from", p + 4, 2, f"0x{int.from_bytes(b[p + 4:p + 6], 'little'):04x}", "", "hexle2"))
        f.append(field("Hops left", p + 6, 1, b[p + 6], "", "u8"))
        f.append(field("Zigbee sequence", p + 7, 1, b[p + 7], "", "u8"))
        p += 8
    if p < len(b):
        f.append(field("Contents", p, len(b) - p, hx(b[p:p + 64])))
    return f


# NFC -------------------------------------------------------------------------------

PREFIX = ["", "http://www.", "https://www.", "http://", "https://", "tel:", "mailto:", "ftp://anonymous:anonymous@", "ftp://ftp.",
          "ftps://", "sftp://", "smb://", "nfs://", "ftp://", "dav://", "news:", "telnet://", "imap:", "rtsp://", "urn:", "pop:",
          "sip:", "sips:", "tftp:", "btspp://", "btl2cap://", "btgoep://", "tcpobex://", "irdaobex://", "file://", "urn:epc:id:",
          "urn:epc:tag:", "urn:epc:pat:", "urn:epc:raw:", "urn:epc:", "urn:nfc:"]


def ndef(b: bytes) -> list[dict]:
    f, p, n = [], 0, 0
    while p < len(b) and n < 32:
        n += 1
        head = b[p]
        short, has_id = bool(head & 0x10), bool(head & 8)
        tag = f" {n}" if n > 1 else ""
        f.append(field("Record header" + tag, p, 1, f"{head:02x}", ("First" if head & 0x80 else "Next") + (", last" if head & 0x40 else "")))
        try:
            tl, q = b[p + 1], p + 2
            f.append(field("Type length" + tag, p + 1, 1, tl))
            length_at = q if short else None
            pl = b[q] if short else struct.unpack(">I", b[q:q + 4])[0]
            f.append(field("Content length" + tag, q, 1 if short else 4, pl, "Recalculated when you edit"))
            q += 1 if short else 4
            il = b[q] if has_id else 0
            q += has_id
        except (IndexError, struct.error) as e:
            raise Cannot("The message is cut short") from e
        if q + tl + il + pl > len(b):
            raise Cannot("The message is cut short")
        typ = b[q:q + tl]
        f.append(field("Record type" + tag, q, tl, typ.decode("latin1"), {b"U": "A link", b"T": "Text", b"Sp": "Smart poster"}.get(
            typ, "Wi-Fi details" if typ == b"application/vnd.wfa.wsc" else "Opens an app" if typ == b"android.com:pkg" else "")))
        q += tl + il
        v = b[q:q + pl]
        if typ == b"U" and v:
            f.append(field("Link start" + tag, q, 1, PREFIX[v[0]] if v[0] < len(PREFIX) else v[0], "Stored as one byte", "u8"))
            f.append(field("Link" + tag, q + 1, pl - 1, v[1:].decode("utf-8", "replace"), "", "text" if short else None, length_at))
        elif typ == b"T" and v:
            k = v[0] & 63
            f.append(field("Language" + tag, q, 1 + k, v[1:1 + k].decode("latin1")))
            f.append(field("Text" + tag, q + 1 + k, pl - 1 - k, v[1 + k:].decode("utf-16" if v[0] & 128 else "utf-8", "replace"), "",
                           "text" if short and not v[0] & 128 else None, length_at))
        elif pl:
            plain = v.decode("utf-8", "replace") if all(32 <= c < 127 or c in (9, 10, 13) for c in v) else hx(v[:64])
            f.append(field("Content" + tag, q, pl, plain, "", "text" if short and plain.encode() == v else None, length_at))
        p = q + pl
        if head & 0x40:
            break
    if p < len(b):
        f.append(field("After the message", p, len(b) - p, hx(b[p:p + 64])))
    return f


# Raw radio, as unsigned 8-bit or float samples ----------------------------------------


def iq(data: bytes, kind: str):
    import numpy as np

    data = data[:64_000_000]
    if kind in ("cu8", "sigmf"):
        v = np.frombuffer(data[:len(data) // 2 * 2], np.uint8).astype(np.float32).reshape(-1, 2)
        return ((v[:, 0] - 127.5) + 1j * (v[:, 1] - 127.5)) / 127.5
    v = np.frombuffer(data[:len(data) // 8 * 8], np.complex64)
    return np.nan_to_num(v, nan=0, posinf=0, neginf=0)


def waterfall(x, wide=360, high=96) -> dict:
    import numpy as np

    n = max(high, 128)
    step = max(1, (len(x) - n) // wide)
    cols = [np.abs(np.fft.fftshift(np.fft.fft(x[i:i + n] * np.hanning(n)))) for i in range(0, max(1, len(x) - n), step)][:wide]
    if not cols or len(x) < n:
        return {"w": 0, "h": 0, "px": ""}
    m = np.log10(np.array(cols).T + 1e-6)
    lo, hi = np.percentile(m, 30), np.percentile(m, 99.8)
    px = (np.clip((m - lo) / max(hi - lo, 1e-6), 0, 1) * 255).astype(np.uint8)[::-1]
    return {"w": px.shape[1], "h": px.shape[0], "px": base64.b64encode(px.tobytes()).decode()}


def pulses(x, rate: float) -> dict:
    """On-off keying: find the pulses, then read short as 0 and long as 1, by pulse or by gap, whichever varies."""
    import numpy as np

    a = np.abs(x)
    k = max(1, int(rate * 20e-6))
    a = np.convolve(a, np.ones(k) / k, "same")
    lo, hi = np.percentile(a, 20), np.percentile(a, 99.9)
    if hi < lo * 2.5 or len(a) < 10:
        return {"messages": [], "why": "No clear pulses above the noise"}
    on = a > (lo + hi) / 2
    edge = np.flatnonzero(np.diff(on.astype(np.int8)))
    if on[0]:
        edge = edge[1:]
    edge = edge[:len(edge) // 2 * 2]
    up, down = edge[::2], edge[1::2]
    if len(up) < 8:
        return {"messages": [], "why": "Too few pulses to read"}
    width = (down - up) / rate * 1e6
    gap = np.append((up[1:] - down[:-1]) / rate * 1e6, 1e9)
    usual = np.median(gap[:-1])
    groups, start = [], 0
    for i, g in enumerate(gap):
        if g > max(usual * 4, 4000):
            groups.append((start, i + 1))
            start = i + 1
    by_gap = np.std(width) / np.mean(width) < 0.2
    out: dict[str, dict] = {}
    for s, e in groups:
        v = gap[s:e - 1] if by_gap else width[s:e]
        if len(v) < 8:
            continue
        mid = (np.percentile(v, 5) + np.percentile(v, 95)) / 2
        bits = "".join("1" if w > mid else "0" for w in v)
        m = out.setdefault(bits, {"bits": bits, "times": 0, "at": float(up[s] / rate), "us": [round(float(w)) for w in width[s:e]][:200]})
        m["times"] += 1
    found = sorted(out.values(), key=lambda m: -m["times"] * len(m["bits"]))[:20]
    return {"messages": found, "coding": "gaps" if by_gap else "pulses", "why": "" if found else "No message could be read"}


# Commands -------------------------------------------------------------------------------


def frame_fields(link: int, b: bytes) -> list[dict]:
    if link == 127:
        n = radiotap(b)
        return [field("Radio header", 0, n, f"{n} bytes", "Added by the receiver")] + wifi(b, n)
    if link == 105:
        return wifi(b)
    if link in (195, 230):
        return zigbee(b)
    return [field("Contents", 0, len(b), hx(b[:64]), f"Link type {link} is not translated")]


def brief(link: int, b: bytes) -> dict:
    try:
        o = radiotap(b) if link == 127 else 0
        if link in (105, 127):
            g, k = wifi_kind(b[o:])
            return {"group": g, "kind": k, "from": mac(b[o + 10:o + 16]) if len(b) >= o + 16 else "", "to": mac(b[o + 4:o + 10])}
        if link in (195, 230):
            d = {x["name"]: x["value"] for x in zigbee(b)}
            return {"group": ZTYPE.get(b[0] & 7, "Other"), "kind": ZTYPE.get(b[0] & 7, "Other"), "from": d.get("From", ""), "to": d.get("To", "")}
    except (Cannot, IndexError, struct.error):
        pass
    return {"group": "Other", "kind": "Not readable", "from": "", "to": ""}


def summary(data: bytes, form: str, rate: float) -> dict:
    if form == "pcap":
        link, frames = pcap(data)
        t0 = frames[0][1] if frames else 0
        return {"kind": "frames", "link": link, "total": len(frames), "seconds": frames[-1][1] - t0 if frames else 0,
                "frames": [{"i": i, "t": round(t - t0, 4), "n": len(b), **brief(link, b)} for i, (_, t, b) in enumerate(frames[:2000])]}
    if form == "ndef":
        return {"kind": "message", "fields": ndef(data), "hex": data.hex()}
    if form in ("cu8", "cf32", "sigmf"):
        x = iq(data, form)
        return {"kind": "radio", "seconds": len(x) / rate, "waterfall": waterfall(x), **pulses(x, rate)}
    raise Cannot("The server can't translate this format yet")


def apply(b: bytes, fields: list[dict], name: str, value) -> bytes:
    """Write a new value into one field and put its length right."""
    f = next((f for f in fields if f["name"] == name and f.get("edit")), None)
    if not f:
        raise Cannot("This field can't be edited")
    e = f["edit"]
    try:
        if e == "text":
            new = str(value).encode()
        elif e == "mac":
            new = bytes.fromhex(str(value).replace(":", "").replace("-", ""))
        elif e.startswith("hexle"):
            new = int(str(value), 16).to_bytes(f["n"], "little")
        else:
            new = int(value).to_bytes(1 if e == "u8" else 2, "little")
    except (ValueError, OverflowError) as x:
        raise Cannot("This value doesn't fit the field") from x
    if e != "text" and len(new) != f["n"]:
        raise Cannot("This value doesn't fit the field")
    out = bytearray(b)
    out[f["at"]:f["at"] + f["n"]] = new
    if e == "text":
        size = out[f["length_at"]] + len(new) - f["n"]
        if not 0 <= size <= 255 or (name == "Name" and size > 32):
            raise Cannot("This text is too long for the field")
        out[f["length_at"]] = size
    return bytes(out)


def seal() -> None:
    """From here on this process can't open a file, make a connection or start a program, so a hostile recording gains nothing."""
    import resource

    resource.setrlimit(resource.RLIMIT_NOFILE, (0, 0))


def main(argv: list[str]) -> dict:
    command, path, form = argv[:3]
    with open(path, "rb") as fh:
        data = fh.read(64_000_000)
    if form not in ("pcap", "ndef"):
        import numpy.fft  # noqa: F401 - while they can still be opened
        import numpy.ma.extras  # noqa: F401
    out = open(argv[4], "wb") if command == "edit" else None  # noqa: SIM115
    seal()
    if command == "summary":
        return summary(data, form, float(argv[3]))
    i = int(argv[3])
    if form == "ndef":
        pos, b, fields = 0, data, ndef(data)
    elif form == "pcap":
        link, frames = pcap(data)
        if not 0 <= i < len(frames):
            raise Cannot("There is no such frame")
        pos, _, b = frames[i]
        fields = frame_fields(link, b)
    else:
        raise Cannot("This recording has no frames")
    if command == "frame":
        return {"fields": fields, "hex": b.hex()}
    ask = json.load(sys.stdin)
    new = apply(b, fields, ask["field"], ask["value"])
    if form == "pcap":
        order = "<" if data[:1] in (b"\xd4", b"\x4d") else ">"
        sizes = struct.pack(order + "II", len(new), len(new))
        data = data[:pos - 8] + sizes + new + data[pos + len(b):]
    else:
        data = new
    out.write(data)
    out.close()
    return {"ok": True}


if __name__ == "__main__":
    import resource

    resource.setrlimit(resource.RLIMIT_CPU, (20, 20))
    resource.setrlimit(resource.RLIMIT_AS, (2 << 30, 2 << 30))
    try:
        print(json.dumps(main(sys.argv[1:])))
    except Cannot as e:
        print(json.dumps({"error": str(e)}))
    except Exception as e:  # noqa: BLE001 - a broken recording must not look like a broken server
        print(json.dumps({"error": f"The recording could not be read ({type(e).__name__})"}))
