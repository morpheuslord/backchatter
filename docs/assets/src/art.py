"""Draws docs/assets/logo*.svg and banner-*.svg.

Lettering becomes outlines, because GitHub shows SVG files without loading fonts.

    pip install fonttools brotli && python docs/assets/src/art.py
"""
import random
from pathlib import Path

from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.transformPen import TransformPen
from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont

OUT = Path(__file__).resolve().parents[1]
SHIELD = "M106 0 213 38V149L106 241 0 149V38Z"
PROMPT = "M31 69H58L96 110 58 153H31L69 110Z M109 98h19v26h-19z M137 78h18v66h-18z M165 89h18v43h-18z"
LOGO = f"{SHIELD} {PROMPT}"

_fonts = {}


def font(weight, width=100):
    key = weight, width
    if key not in _fonts:
        f = TTFont(OUT / "fonts/archivo.woff2")
        axes = {a.axisTag: a for a in f["fvar"].axes}
        pos = {"wght": weight, "wdth": width}
        _fonts[key] = instantiateVariableFont(f, {t: pos.get(t, a.defaultValue) for t, a in axes.items()})
    return _fonts[key]


def text(s, x, y, size, weight=500, width=100, anchor="start", track=0):
    f = font(weight, width)
    glyphs, cmap, adv = f.getGlyphSet(), f.getBestCmap(), f["hmtx"]
    k = size / f["head"].unitsPerEm
    names = [cmap[ord(c)] for c in s]
    total = sum(adv[n][0] * k + track for n in names) - track
    x -= {"start": 0, "end": total, "middle": total / 2}[anchor]
    pen = SVGPathPen(glyphs, ntos=lambda v: f"{v:.1f}".rstrip("0").rstrip("."))
    for n in names:
        glyphs[n].draw(TransformPen(pen, (k, 0, 0, -k, x, y)))
        x += adv[n][0] * k + track
    return pen.getCommands()


# Invented apps. The pattern is the point: who is busy, and who has a reason to be.
rng = random.Random(7)
day = sorted({round(rng.triangular(7.2, 22.8, 19), 2) for _ in range(70)})[:58]
LANES = [
    ("Idle Quest", "Opened 10 days ago", [i / 4 for i in range(96)], "96", "stop"),
    ("Flashlight", "Opened a month ago", [2.1, 8.3, 14.2, 20.4], "4", "leak"),
    ("Browser", "Open today", day, "58", "ink"),
    ("Photo Backup", "Opened yesterday", [3 + i / 14 for i in range(20)], "20", "ink"),
]
THEMES = {
    "dark": dict(bg="#000", ink="#fafafa", dim="#a5a5a5", line="#292929", night="#141414", stop="#ff6161", leak="#ff9838"),
    "light": dict(bg="#fff", ink="#090909", dim="#5d5d5d", line="#e1e1e1", night="#f2f2f2", stop="#c4142b", leak="#b04a00"),
}


def banner(t):
    W, H, L, R, top, rh = 1280, 600, 300, 1120, 262, 68
    X = lambda h: L + h / 24 * (R - L)
    o = [f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}" role="img" aria-labelledby="t d">',
         '<title id="t">Backchatter</title><desc id="d">A day of background network contacts for four example apps. '
         'Idle Quest, last opened 10 days ago, made 96. Flashlight made 4, Browser 58 and Photo Backup 20.</desc>',
         # One sweep through the day, then it stays still.
         "<style>.k{animation:k .01s both}@keyframes k{from{opacity:0}}"
         f".h{{animation:h 4.8s linear both}}@keyframes h{{from{{transform:none}}99%{{opacity:1}}to{{transform:translateX({R - L}px);opacity:0}}}}"
         ".n{animation:k .3s 4.8s both}@media (prefers-reduced-motion:reduce){.k,.n{animation:none}.h{display:none}}</style>",
         f'<rect width="{W}" height="{H}" rx="20" fill="{t["bg"]}"/>',
         f'<path transform="translate(56 50) scale(.5)" fill="{t["ink"]}" fill-rule="evenodd" d="{LOGO}"/>',
         f'<path fill="{t["ink"]}" d="{text("Backchatter", 186, 136, 92, 700, 104, track=-2)}"/>',
         f'<path fill="{t["dim"]}" d="{text("What your apps do while the screen is off", 1224, 132, 25, 450, anchor="end")}"/>']
    end = top + rh * len(LANES)
    for a, b in ((0, 7), (23, 24)):
        o.append(f'<rect x="{X(a):.0f}" y="{top - 34}" width="{X(b) - X(a):.0f}" height="{end - top + 34}" fill="{t["night"]}"/>')
    o.append(f'<path fill="{t["dim"]}" d="{text("Screen off", X(0) + 12, top - 11, 18, 500)}"/>')
    o.append(f'<path fill="{t["dim"]}" d="{text("Contacts", 1224, top - 11, 18, 500, anchor="end")}"/>')
    for i, (name, when, hits, n, tone) in enumerate(LANES):
        y = top + i * rh
        o.append(f'<path stroke="{t["line"]}" d="M56 {y + rh}H1224"/>')
        o.append(f'<path fill="{t["ink"]}" d="{text(name, 56, y + 32, 25, 600)}"/>')
        o.append(f'<path fill="{t["dim"]}" d="{text(when, 56, y + 55, 18, 450)}"/>')
        o.append(f'<path class="n" fill="{t[tone]}" d="{text(n, 1224, y + 44, 30, 650, anchor="end")}"/>')
        for h in hits:
            o.append(f'<rect class="k" style="animation-delay:{h / 24 * 4.8:.2f}s" x="{X(h) + 1:.1f}" y="{y + 16}" width="3.5" height="{rh - 30}" fill="{t[tone]}"/>')
    for h in range(0, 25, 6):
        a = "start" if h == 0 else "end" if h == 24 else "middle"
        o.append(f'<path fill="{t["dim"]}" d="{text(f"{h:02}:00", X(h), end + 32, 18, 450, anchor=a)}"/>')
    o.append(f'<path class="h" stroke="{t["ink"]}" stroke-width="2" d="M{L} {top - 34}V{end}"/></svg>')
    return "".join(o)


def svg(body, box):
    return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{box}">{body}</svg>'


if __name__ == "__main__":
    for name, t in THEMES.items():
        (OUT / f"banner-{name}.svg").write_text(banner(t))
    (OUT / "logo.svg").write_text(svg(f'<path fill="currentColor" fill-rule="evenodd" d="{LOGO}"/>', "0 0 213 241"))
    (OUT / "favicon.svg").write_text(svg(
        "<style>path{fill:#000}@media(prefers-color-scheme:dark){path{fill:#fff}}</style>"
        f'<path fill-rule="evenodd" d="{LOGO}"/>', "-14 0 241 241"))
