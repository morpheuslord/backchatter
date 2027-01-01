"""Where a transmitter probably stands, worked out from where it was heard and how strongly.

The same steps and limits as guess() and walk() in the app's lib/street.dart, so phone and server give the same answer for the same readings.
The app places towers with guess() and Wi-Fi with walk(). It places no Bluetooth, so here that is guess() too.
"""

import math
from collections.abc import Iterable

# Wi-Fi and Bluetooth reach tens of metres, so one place already says something. A tower reaches kilometres.
TOWER = {"grid": 60, "need": 4, "wide": 300, "floor": 200}
WALK = {"grid": 25, "need": 3, "floor": 25}
NEAR = {"grid": 20, "need": 1, "wide": 300, "floor": 60}


def metres(la: float, lo: float, lb: float, ob: float) -> float:
    a = (math.sin(math.radians(lb - la) / 2) ** 2
         + math.cos(math.radians(la)) * math.cos(math.radians(lb)) * math.sin(math.radians(ob - lo) / 2) ** 2)
    return 12742000 * math.asin(math.sqrt(min(1, a)))


def square(lat: float, lon: float, grid: float) -> tuple[int, int]:
    return math.floor(lat * 111320 / grid), math.floor(lon * 111320 * math.cos(math.radians(lat)) / grid)


def guess(heard: Iterable[tuple[float, float, int]], grid: float, need: int, wide: float, floor: float) -> dict | None:
    """heard: (lat, lon, dBm). Places within `grid` metres count as one, with their strongest reading. None while there are
    fewer than `need` places, or while they lie within `wide` metres. `off` is the radius it should lie in, `places` how many count."""
    cells: dict[tuple, tuple] = {}
    for h in heard:
        if -140 < h[2] < 0:
            k = square(h[0], h[1], grid)
            if k not in cells or h[2] > cells[k][2]:
                cells[k] = h
    spots = list(cells.values())
    if not spots or len(spots) < need:
        return None
    best = max(spots, key=lambda h: h[2])
    if need > 1 and max(metres(best[0], best[1], h[0], h[1]) for h in spots) < wide:
        return None
    w = [10 ** (h[2] / 20) for h in spots]
    lat = sum(h[0] * k for h, k in zip(spots, w, strict=True)) / sum(w)
    lon = (best[1] + sum(((h[1] - best[1] + 540) % 360 - 180) * k for h, k in zip(spots, w, strict=True)) / sum(w) + 540) % 360 - 180
    spread = math.sqrt(sum(metres(lat, lon, h[0], h[1]) ** 2 * k for h, k in zip(spots, w, strict=True)) / sum(w))
    return {"lat": lat, "lon": lon, "off": max(floor, spread, metres(lat, lon, best[0], best[1])), "places": len(spots)}


def freq_mhz(band: str | None, channel: int | None) -> float:
    ch = channel or 0
    low = 2484 if ch == 14 else 2407 + 5 * ch
    f = {"6 GHz": 5950 + 5 * ch, "5 GHz": 5000 + 5 * ch, "2.4 GHz": low}.get(band or "", 5000 + 5 * ch if ch >= 32 else low if ch >= 1 else 2442)
    return min(7125, max(2400, f))


def rssi_metres(level: float, mhz: float, n: float = 3, at_1m: float = -40) -> float:
    """The rough distance to an access point, good to a factor of about two."""
    return min(5000, max(0.5, 10 ** ((at_1m - 20 * math.log10(mhz / 2442) - level) / (10 * n))))


def walk(heard: Iterable[tuple[float, float, int]], band: str | None, channel: int | None, grid: float, need: int, floor: float) -> tuple[dict | None, str]:
    """heard: (lat, lon, dBm). Where the rough distances from several spots meet, by weighted least squares. Otherwise None and why:
    "few" spots, or too close together, all in one "line", so it could be on either side, or distances that don't "agree"."""
    mhz = freq_mhz(band, channel)
    cells: dict[tuple, tuple] = {}
    for h in heard:
        if -140 < h[2] < 0:
            k, d = square(h[0], h[1], grid), rssi_metres(h[2], mhz)
            if k not in cells or d < cells[k][2]:
                cells[k] = (h[0], h[1], d, 10 ** (h[2] / 20))
    spots = list(cells.values())
    if len(spots) < need:
        return None, "few"
    lat0, lon0 = sum(s[0] for s in spots) / len(spots), sum(s[1] for s in spots) / len(spots)
    mx = 111320 * math.cos(math.radians(lat0))
    pts = [((s[1] - lon0) * mx, (s[0] - lat0) * 111320, s[2], s[3]) for s in spots]
    if all(max(p[i] for p in pts) - min(p[i] for p in pts) < grid for i in (0, 1)):
        return None, "few"
    near = min(reversed(pts), key=lambda p: p[2])  # of equals the last, as in the app
    rx, ry, rd, _ = near
    saa = sab = sbb = sac = sbc = 0.0
    for p in pts:
        if p is near:
            continue
        x, y, d, w = p
        a, b, c = 2 * (x - rx), 2 * (y - ry), (x * x + y * y - d * d) - (rx * rx + ry * ry - rd * rd)
        saa += w * a * a
        sab += w * a * b
        sbb += w * b * b
        sac += w * a * c
        sbc += w * b * c
    det = saa * sbb - sab * sab
    if abs(det) < (saa + sbb) * (saa + sbb) * 1e-3:
        return None, "line"
    x, y = (sac * sbb - sbc * sab) / det, (saa * sbc - sab * sac) / det
    miss = sum(p[3] * (math.hypot(p[0] - x, p[1] - y) - p[2]) ** 2 for p in pts) / sum(p[3] for p in pts)
    off = max(floor, 1.5 * math.sqrt(miss))
    return (None, "agree") if off > 2000 else ({"lat": lat0 + y / 111320, "lon": lon0 + x / mx, "off": off}, "")
