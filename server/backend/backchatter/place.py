"""Where a transmitter probably stands, worked out from where it was heard and how strongly.

The same steps and limits as guess() in the app's lib/street.dart, so phone and server give the same answer for the same readings.
"""

import math
from collections.abc import Iterable

# Wi-Fi and Bluetooth reach tens of metres, so one place already says something. A tower reaches kilometres.
TOWER = {"grid": 60, "need": 4, "wide": 300, "floor": 200}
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
