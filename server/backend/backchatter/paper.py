"""A plain report as a PDF: paragraphs of text in the two fonts that every reader has. Nothing is embedded."""

import re
from datetime import UTC, datetime

# How wide each character from 32 to 255 is, in thousandths of the font size, as Adobe published it for Helvetica and Helvetica-Bold.
WIDTHS = [[int(w) for w in t.split()] for t in ("""
    278 278 355 556 556 889 667 191 333 333 389 584 278 333 278 278 556 556 556 556 556 556 556 556 556 556 278 278
    584 584 584 556 1015 667 667 722 722 667 611 778 722 278 500 667 556 833 722 778 667 778 722 667 611 722 667 944
    667 667 611 278 278 278 469 556 333 556 556 500 556 556 278 556 556 222 222 500 222 833 556 556 556 556 333 500
    278 556 500 722 500 500 500 334 260 334 584 350 556 350 222 556 333 1000 556 556 333 1000 667 333 1000 350 611 350
    350 222 222 333 333 350 556 1000 333 1000 500 333 944 350 500 667 278 333 556 556 556 556 260 556 333 737 370 556
    584 333 737 333 400 584 333 333 333 556 537 278 333 333 365 556 834 834 834 611 667 667 667 667 667 667 1000 722
    667 667 667 667 278 278 278 278 722 722 778 778 778 778 778 584 778 722 722 722 722 667 667 611 556 556 556 556
    556 556 889 500 556 556 556 556 278 278 278 278 556 556 556 556 556 556 556 584 611 556 556 556 556 500 556 500""", """
    278 333 474 556 556 889 722 238 333 333 389 584 278 333 278 278 556 556 556 556 556 556 556 556 556 556 333 333
    584 584 584 611 975 722 722 722 722 667 611 778 722 278 556 722 611 833 722 778 667 778 722 667 611 722 667 944
    667 667 611 333 278 333 584 556 333 556 611 556 611 556 333 611 611 278 278 556 278 889 611 611 611 611 389 556
    333 611 556 778 556 556 500 389 280 389 584 350 556 350 278 556 500 1000 556 556 333 1000 667 333 1000 350 611 350
    350 278 278 500 500 350 556 1000 333 1000 556 333 944 350 500 667 278 333 556 556 556 556 280 556 333 737 370 556
    584 333 737 333 400 584 333 333 333 611 556 278 333 333 365 556 834 834 834 611 722 722 722 722 722 722 1000 722
    667 667 667 667 278 278 278 278 722 722 778 778 778 778 778 584 778 722 722 722 722 667 667 611 556 556 556 556
    556 556 889 556 556 556 556 556 278 278 278 278 611 611 611 611 611 611 611 584 611 611 611 611 611 556 611 556""")]
WIDE, HIGH, EDGE = 595.28, 841.89, 56.69  # A4 with 2 cm on each side


def plain(text: object) -> bytes:
    """The text in the fonts' own character set. A character they don't have becomes a question mark, a control character a space."""
    return re.sub(rb"[\x00-\x1f\x7f\x81\x8d\x8f\x90\x9d]", b" ", str(text).encode("cp1252", "replace"))


def width(text: bytes, size: float, bold: bool) -> float:
    return sum(WIDTHS[bold][c - 32] for c in text) * size / 1000


def wrap(text: object, room: float, size: float, bold: bool) -> list[bytes]:
    """Lines that fit. Breaks between words, and inside one that is longer than a line."""
    out = []
    for part in str(text).splitlines() or [""]:
        line, used = b"", 0.0
        for word in re.findall(rb" *[^ ]+| +$", plain(part)):
            w = width(word, size, bold)
            if used + w > room and line:
                out.append(line)
                word = word.lstrip(b" ")
                line, used, w = b"", 0.0, width(word, size, bold)
            if w <= room:
                line, used = line + word, used + w
                continue
            for c in word:
                w = WIDTHS[bold][c - 32] * size / 1000
                if used + w > room and line:
                    out.append(line)
                    line, used = b"", 0.0
                line, used = line + bytes([c]), used + w
        out.append(line)
    return out


class Paper:
    """Write from top to bottom, then take the file with done()."""

    def __init__(self, title: str) -> None:
        self.title, self.pages, self.y = title, [[]], HIGH - EDGE

    def _line(self, text: bytes, x: float, y: float, size: float, bold: bool, grey: bool) -> None:
        safe = re.sub(rb"([\\()])", rb"\\\1", text)
        self.pages[-1].append(b"%s rg /F%d %g Tf 1 0 0 1 %.2f %.2f Tm (%s) Tj" % (b".33 .33 .33" if grey else b"0 0 0", bold, size, x, y, safe))

    def row(self, *cells: tuple[object, float, float], size: float = 10, leading: float = 14, bold: bool = False, grey: bool = False, before: float = 0) -> None:
        """Texts next to each other, each with its left side and its width. They go on over as many pages as they need."""
        columns = [(x, wrap(text, room, size, bold)) for text, x, room in cells]
        if self.y < HIGH - EDGE:
            self.y -= before
        for n in range(max(len(lines) for _, lines in columns)):
            if self.y - leading < EDGE:
                self.pages.append([])
                self.y = HIGH - EDGE
            self.y -= leading
            for x, lines in columns:
                if n < len(lines):
                    self._line(lines[n], x, self.y + leading - size, size, bold, grey)

    def text(self, text: object, **style: float | bool) -> None:
        self.row((text, EDGE, WIDE - 2 * EDGE), **style)

    def done(self) -> bytes:
        count = len(self.pages)
        kids = b" ".join(b"%d 0 R" % (6 + 2 * n) for n in range(count))
        name = b"FEFF" + self.title.encode("utf-16-be", "replace").hex().encode()
        parts = [b"<</Type/Catalog/Pages 2 0 R>>", b"<</Type/Pages/Count %d/Kids[%s]>>" % (count, kids),
                 *(b"<</Type/Font/Subtype/Type1/BaseFont/%s/Encoding/WinAnsiEncoding>>" % f for f in (b"Helvetica", b"Helvetica-Bold")),
                 b"<</Title<%s>/Author(Backchatter)/CreationDate(D:%s)>>" % (name, datetime.now(UTC).strftime("%Y%m%d%H%M%SZ").encode())]
        for n, lines in enumerate(self.pages):
            body = b"BT\n" + b"\n".join(lines) + b"\nET"
            parts += [b"<</Type/Page/Parent 2 0 R/MediaBox[0 0 %g %g]/Resources<</Font<</F0 3 0 R/F1 4 0 R>>>>/Contents %d 0 R>>" % (WIDE, HIGH, 7 + 2 * n),
                      b"<</Length %d>>stream\n%s\nendstream" % (len(body), body)]
        out, at = bytearray(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n"), []
        for n, part in enumerate(parts, 1):
            at.append(len(out))
            out += b"%d 0 obj\n%s\nendobj\n" % (n, part)
        start = len(out)
        out += b"xref\n0 %d\n0000000000 65535 f \n" % (len(parts) + 1) + b"".join(b"%010d 00000 n \n" % a for a in at)
        return bytes(out + b"trailer<</Size %d/Root 1 0 R/Info 5 0 R>>\nstartxref\n%d\n%%%%EOF\n" % (len(parts) + 1, start))
