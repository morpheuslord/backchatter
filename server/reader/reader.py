"""USB NFC reader helper. Reads, writes and locks NFC Forum Type 2 tags (NTAG213, 215, 216) through PC/SC.

It talks only to Redis: it says every few seconds that a reader is connected, and takes one job at a time from the web interface.
"""

import base64
import json
import os
import time

# Size byte of the capability container: name, page of the dynamic lock bytes, and the bytes that lock every page.
CHIPS = {0x12: ("NTAG213", 0x28, [0xFF, 0x0F, 0x3F, 0]), 0x3E: ("NTAG215", 0x82, [0xFF, 0x00, 0x0F, 0]), 0x6D: ("NTAG216", 0xE2, [0xFF, 0x3F, 0x7F, 0])}


class TagError(Exception):
    pass


class Tag:
    """`send` takes an APDU and returns (data, sw1, sw2)."""

    def __init__(self, send):
        self.send = send

    def apdu(self, a: list[int], what: str) -> list[int]:
        data, sw1, sw2 = self.send(a)
        if (sw1, sw2) != (0x90, 0):
            raise TagError(what)
        return list(data)

    def uid(self) -> str:
        return ":".join(f"{b:02x}" for b in self.apdu([0xFF, 0xCA, 0, 0, 0], "The tag was taken away too soon"))

    def read(self, page: int) -> list[int]:
        """Four pages at once."""
        d = self.apdu([0xFF, 0xB0, 0, page, 16], "The tag could not be read")
        if len(d) != 16:
            raise TagError("The tag could not be read")
        return d

    def write(self, page: int, data: list[int]) -> None:
        self.apdu([0xFF, 0xD6, 0, page, 4, *data], "The tag refused the write")

    def capability(self) -> list[int]:
        cc = self.read(0)[12:]
        if cc[0] != 0xE1:
            raise TagError("This is not an NFC Forum Type 2 tag")
        return cc

    def memory(self, size: int, need: int | None = None) -> list[int]:
        out: list[int] = []
        while len(out) < min(size, need or size):
            out += self.read(4 + len(out) // 4)
        return out[:size]

    def find(self, size: int) -> tuple[int, int, int]:
        """Where the NDEF block starts, where its content starts, and its length. Blocks before it are kept."""
        m, p = self.memory(size, 32), 0
        while p < len(m):
            kind = m[p]
            if kind == 0:
                p += 1
                continue
            if kind == 0xFE or p + 1 >= len(m):
                break
            long = m[p + 1] == 0xFF
            if long and p + 3 >= len(m):
                break
            n, body = ((m[p + 2] << 8) + m[p + 3], p + 4) if long else (m[p + 1], p + 2)
            if kind == 3:
                return p, body, n
            p = body + n
        return min(p, len(m)) if p < len(m) else 0, 0, 0

    def ndef(self, size: int) -> bytes:
        _, body, n = self.find(size)
        if body + n > size:
            raise TagError("The message on the tag is damaged")
        return bytes(self.memory(size, body + n)[body:body + n]) if n else b""


def about(t: Tag) -> dict:
    uid = t.uid()
    cc = t.capability()
    return {"uid": uid, "chip": CHIPS.get(cc[2], ("Type 2 tag",))[0], "locked": bool(cc[3] & 0x0F), "size": cc[2] * 8}


def write(t: Tag, ndef: bytes, lock: bool) -> dict:
    a = about(t)
    if a["locked"]:
        raise TagError("This tag is locked")
    chip = CHIPS.get(a["size"] // 8)
    if lock and not chip:
        raise TagError("The reader doesn't know how to lock this kind of tag")
    start, _, _ = t.find(a["size"])
    head = [3, len(ndef)] if len(ndef) < 255 else [3, 255, len(ndef) >> 8, len(ndef) & 255]
    keep = t.memory(a["size"], start + 4)[:start]
    whole = keep + head + list(ndef)
    if len(whole) > a["size"]:
        raise TagError(f"{len(whole) - a['size']} bytes too long for this {a['chip']}")
    if len(whole) < a["size"]:
        whole.append(0xFE)
    whole += [0] * (-len(whole) % 4)
    # The length goes last, so a tag taken away too soon reads as empty and never as half a message.
    first, end = start // 4, (start + len(head) - 1) // 4
    empty = (keep + [3, 0, 0xFE] + [0] * 8)[:(end + 1) * 4]
    for p in range(first, end + 1):
        t.write(4 + p, empty[p * 4:p * 4 + 4])
    for p in [*range(end + 1, len(whole) // 4), *range(end, first - 1, -1)]:
        t.write(4 + p, whole[p * 4:p * 4 + 4])
    if t.ndef(a["size"]) != ndef:
        raise TagError("The tag holds something else than what was written. Try again")
    if lock:
        cc = t.capability()
        t.write(3, [*cc[:3], 0x0F])
        t.write(chip[1], chip[2])
        t.write(2, [0, 0, 0xFF, 0xFF])
        a["locked"] = True
    return a


def do(t: Tag, job: dict) -> dict:
    if job["do"] == "write":
        return write(t, base64.b64decode(job["ndef"]), job["lock"])
    a = about(t)
    return a | {"ndef": base64.b64encode(t.ndef(a["size"])).decode()}


def loop(redis, readers, connect, tick=time.sleep, forever=lambda: True) -> None:
    """`readers()` lists the connected readers. `connect(reader)` returns a Tag, or None when nothing lies on it."""
    while forever():
        try:
            found = readers()
        except Exception as e:  # noqa: BLE001 - pcscd restarting or a reader being pulled out
            print(f"reader: {e}", flush=True)
            found = []
        if not found:
            redis.delete("nfc:reader")
            tick(2)
            continue
        redis.set("nfc:reader", json.dumps({"name": str(found[0])}), ex=10)
        raw = redis.lpop("nfc:jobs")
        if not raw:
            tick(0.5)
            continue
        job = json.loads(raw)
        answer = {"state": "failed", "why": "No tag was held to the reader within 45 seconds"}
        end = time.monotonic() + 45
        while time.monotonic() < end:
            redis.set("nfc:reader", json.dumps({"name": str(found[0])}), ex=10)
            if redis.llen("nfc:jobs"):
                answer = {"state": "failed", "why": "A newer job took over"}
                break
            try:
                t = connect(found[0])
                if t:
                    answer = {"state": "done", **do(t, job)}
                    break
            except TagError as e:
                answer = {"state": "failed", "why": str(e)}
                break
            except Exception as e:  # noqa: BLE001
                answer = {"state": "failed", "why": f"The reader stopped answering ({type(e).__name__})"}
                break
            tick(0.3)
        redis.set(f"nfc:job:{job['id']}", json.dumps(answer | {"do": job["do"]}), ex=180)


def main() -> None:
    from redis import Redis
    from smartcard.Exceptions import CardConnectionException, NoCardException
    from smartcard.System import readers

    def connect(r):
        c = r.createConnection()
        try:
            c.connect()
        except (NoCardException, CardConnectionException):
            return None
        return Tag(c.transmit)

    loop(Redis.from_url(os.environ["REDIS_URL"]), readers, connect)


if __name__ == "__main__":
    main()
