import re

from backchatter.paper import EDGE, WIDE, Paper, width, wrap


def texts(pdf: bytes) -> list[bytes]:
    return [re.sub(rb"\\([\\()])", rb"\1", t) for t in re.findall(rb"Tm \((.*)\) Tj", pdf)]


def test_every_word_arrives_and_fits():
    room = WIDE - 2 * EDGE
    said = "One (odd) \\ line) with Ümlaut and € " + "x" * 400 + " end\nsecond\n\nfourth"
    p = Paper("Report")
    p.text(said)
    got = texts(p.done())
    assert b"".join(got).replace(b" ", b"") == said.replace(" ", "").replace("\n", "").encode("cp1252")
    assert all(width(line, 10, False) <= room for line in got)
    assert wrap("", room, 10, False) == [b""]


def test_text_cant_leave_its_place():
    p = Paper("T)>> /OpenAction (\n")
    p.text("a) Tj ET endstream endobj 1 0 obj <</OpenAction 9 0 R>> (\x00\x07\r\\")
    p.text("日本")
    pdf = p.done()
    assert b"Title<FEFF" in pdf and pdf.count(b" obj\n") == 7
    assert rb"(a\) Tj ET" in pdf and rb"\\) Tj" in pdf and b"(??) Tj" in pdf


def test_pages_and_places_add_up():
    p = Paper("Long")
    for n in range(300):
        p.row((f"name {n}", EDGE, 100), ("v " * 90, EDGE + 110, 300))
    pdf = p.done()
    pages = len(re.findall(rb"/Type/Page/", pdf))
    assert pages > 3 and b"/Count %d/" % pages in pdf
    start = int(re.search(rb"startxref\n(\d+)", pdf)[1])
    for n, at in enumerate(re.findall(rb"(\d{10}) 00000 n", pdf[start:]), 1):
        assert pdf[int(at):].startswith(b"%d 0 obj" % n)
    assert all(float(y) >= EDGE for y in re.findall(rb"1 0 0 1 [\d.]+ ([\d.]+) Tm", pdf))
