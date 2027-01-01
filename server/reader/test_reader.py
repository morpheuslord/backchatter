"""The helper against a tag made of memory: NTAG rules, one-way lock bits, and a tag pulled away half way."""

import base64
import json

import pytest
from reader import Tag, TagError, about, do, loop, write


class Fake:
    def __init__(self, size=0x12, factory=True, fail_after=None):
        pages = {0x12: 45, 0x3E: 135, 0x6D: 231}[size]
        self.m = bytearray(pages * 4)
        self.m[0:8] = bytes.fromhex("04a21c3a7e114080")
        self.m[12:16] = bytes([0xE1, 0x10, size, 0])
        if factory:
            self.m[16:24] = bytes.fromhex("0103a00c340300fe")
        self.left = fail_after
        self.writes = []

    def send(self, a):
        if a[:2] == [0xFF, 0xCA]:
            return list(self.m[0:3] + self.m[4:8]), 0x90, 0
        p = a[3]
        if a[1] == 0xB0:
            return list((self.m + self.m[:16])[p * 4:p * 4 + 16]), 0x90, 0
        if self.left is not None:
            if self.left == 0:
                return [], 0x63, 0
            self.left -= 1
        d = a[5:9]
        if p in (2, 3):  # one-time bits
            old = self.m[p * 4:p * 4 + 4]
            d = [old[i] | d[i] for i in range(4)] if p == 3 else [old[0], old[1], old[2] | d[2], old[3] | d[3]]
        elif p < 16 and self.m[10] == 0xFF and self.m[11] == 0xFF:
            return [], 0x63, 0
        self.m[p * 4:p * 4 + 4] = bytes(d)
        self.writes.append(p)
        return [], 0x90, 0


LINK = bytes.fromhex("d1010c5504") + b"example.com"


@pytest.mark.parametrize("size,n", [(0x12, 16), (0x12, 0), (0x12, 137), (0x3E, 254), (0x3E, 255), (0x3E, 400), (0x6D, 860)])
@pytest.mark.parametrize("factory", [True, False])
def test_write_and_read_back(size, n, factory):
    f = Fake(size, factory)
    data = bytes(i % 251 for i in range(n))
    if factory and n == 137:
        assert len(data) + 7 == 144
    write(Tag(f.send), data, False)
    assert Tag(f.send).ndef(size * 8) == data
    if factory:
        assert f.m[16:21] == bytes.fromhex("0103a00c34"), "the lock control block must stay"
    assert not any(p >= 4 + size * 2 for p in f.writes), "only the user memory may be written"


def test_too_long_leaves_the_tag_alone():
    f = Fake()
    with pytest.raises(TagError, match="too long"):
        write(Tag(f.send), b"x" * 200, False)
    assert not f.writes


@pytest.mark.parametrize("after", range(0, 8))
def test_pulled_away_reads_as_empty_or_whole(after):
    f = Fake(fail_after=after)
    try:
        write(Tag(f.send), LINK, False)
    except TagError:
        pass
    assert Tag(f.send).ndef(144) in (b"", LINK)


def test_lock():
    f = Fake()
    assert write(Tag(f.send), LINK, True)["locked"]
    assert f.m[10:12] == b"\xff\xff" and f.m[15] == 0x0F and f.m[0x28 * 4:0x28 * 4 + 3] == bytes([0xFF, 0x0F, 0x3F])
    with pytest.raises(TagError, match="locked"):
        write(Tag(f.send), b"new", False)
    assert about(Tag(f.send))["chip"] == "NTAG213"


def test_not_a_type_2_tag():
    f = Fake()
    f.m[12] = 0
    with pytest.raises(TagError, match="Type 2"):
        do(Tag(f.send), {"do": "read"})


class Store(dict):
    def __init__(self):
        self.jobs = []

    def set(self, k, v, ex=None):
        self[k] = v

    def delete(self, k):
        self.pop(k, None)

    def lpop(self, k):
        return self.jobs.pop(0) if self.jobs else None

    def llen(self, k):
        return len(self.jobs)


def test_loop():
    s, f, turns = Store(), Fake(), iter([1, 1, 1])
    s.jobs.append(json.dumps({"id": "a", "do": "write", "ndef": base64.b64encode(LINK).decode(), "lock": False}))
    nothing = iter([None, None])
    forever = lambda: next(turns, 0)
    loop(s, lambda: ["ACR122U"], lambda r: next(nothing, Tag(f.send)), tick=lambda x: None, forever=forever)
    assert json.loads(s["nfc:job:a"])["state"] == "done" and json.loads(s["nfc:reader"])["name"] == "ACR122U"
    s.jobs.append(json.dumps({"id": "b", "do": "read"}))
    turns = iter([1, 1])
    loop(s, lambda: ["ACR122U"], lambda r: Tag(f.send), tick=lambda x: None, forever=lambda: next(turns, 0))
    assert base64.b64decode(json.loads(s["nfc:job:b"])["ndef"]) == LINK
    turns = iter([1])
    loop(s, lambda: [], None, tick=lambda x: None, forever=lambda: next(turns, 0))
    assert "nfc:reader" not in s
