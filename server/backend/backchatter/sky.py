"""Satellites: where they were, what the phone heard, and signals that don't fit."""

import math
from datetime import UTC, datetime, timedelta

from fastapi import APIRouter
from sgp4 import omm
from sgp4.api import Satrec, jday

from . import db

router = APIRouter(prefix="/api/satellites")
# CelesTrak names carry the PRN, which is what a phone reports.
SYSTEMS = {"GPS": "gps-ops", "GLONASS": "glo-ops", "Galileo": "galileo", "BeiDou": "beidou"}


def satrec(fields: dict) -> Satrec:
    s = Satrec()
    omm.initialize(s, fields)
    return s


def gmst(jd: float) -> float:
    t = (jd - 2451545.0) / 36525
    s = 67310.54841 + (876600 * 3600 + 8640184.812866) * t + 0.093104 * t * t - 6.2e-6 * t**3
    return math.radians((s % 86400) / 240)


def position(s: Satrec, when: datetime) -> tuple[float, float, float, tuple] | None:
    """Latitude, longitude, height in km and the earth-fixed vector."""
    jd, fr = jday(when.year, when.month, when.day, when.hour, when.minute, when.second + when.microsecond / 1e6)
    err, r, _ = s.sgp4(jd, fr)
    if err:
        return None
    g = gmst(jd + fr)
    x, y, z = r[0] * math.cos(g) + r[1] * math.sin(g), -r[0] * math.sin(g) + r[1] * math.cos(g), r[2]
    lon, p, a, e2 = math.atan2(y, x), math.hypot(x, y), 6378.137, 0.00669437999014
    lat = math.atan2(z, p * (1 - e2))
    for _i in range(5):
        n = a / math.sqrt(1 - e2 * math.sin(lat) ** 2)
        h = p / math.cos(lat) - n
        lat = math.atan2(z, p * (1 - e2 * n / (n + h)))
    return math.degrees(lat), math.degrees(lon), h, (x, y, z)


def look(ecef: tuple, lat: float, lon: float) -> tuple[float, float]:
    """Azimuth and elevation as seen from the ground."""
    la, lo = math.radians(lat), math.radians(lon)
    n = 6378.137 / math.sqrt(1 - 0.00669437999014 * math.sin(la) ** 2)
    ox, oy, oz = n * math.cos(la) * math.cos(lo), n * math.cos(la) * math.sin(lo), n * (1 - 0.00669437999014) * math.sin(la)
    dx, dy, dz = ecef[0] - ox, ecef[1] - oy, ecef[2] - oz
    e = -math.sin(lo) * dx + math.cos(lo) * dy
    nn = -math.sin(la) * math.cos(lo) * dx - math.sin(la) * math.sin(lo) * dy + math.cos(la) * dz
    u = math.cos(la) * math.cos(lo) * dx + math.cos(la) * math.sin(lo) * dy + math.sin(la) * dz
    return math.degrees(math.atan2(e, nn)) % 360, math.degrees(math.asin(u / math.sqrt(dx * dx + dy * dy + dz * dz)))


async def orbits(when: datetime) -> list[dict]:
    """The newest elements at or before the moment, or the first after it."""
    return await db.rows(
        "SELECT DISTINCT ON (norad) norad, epoch, name, omm FROM orbits ORDER BY norad, (epoch<=%s) DESC, abs(extract(epoch FROM epoch-%s))",
        when, when)


@router.get("")
async def satellites(at: datetime | None = None, device: str | None = None):
    when = (at or datetime.now(UTC)).astimezone(UTC)
    d, a = ("AND device=%s", [device]) if device else ("", [])
    heard = await db.row(
        f"SELECT id,at,device,body,lat,lon FROM records WHERE kind='sat.seen' AND at BETWEEN %s AND %s {d} ORDER BY at DESC LIMIT 1",
        when - timedelta(hours=6), when + timedelta(seconds=1), *a)
    here = heard if heard and heard["lat"] is not None else await db.row(
        f"SELECT lat,lon FROM records WHERE lat IS NOT NULL AND at<=%s {d} ORDER BY at DESC LIMIT 1", when, *a)
    sats = []
    for o in await orbits(when):
        s = satrec(o["omm"])
        p = position(s, when)
        if not p:
            continue
        x = {"norad": o["norad"], "name": o["name"], "system": o["omm"].get("SYSTEM"), "prn": o["omm"].get("PRN"),
             "lat": p[0], "lon": p[1], "km": p[2], "epoch": o["epoch"]}
        period = 2 * math.pi / s.no_kozai
        x["minutes"] = period
        x["path"] = [[q[1], q[0]] for i in range(-12, 13) if (q := position(s, when + timedelta(minutes=period * i / 24)))]
        if here:
            x["az"], x["el"] = look(p[3], here["lat"], here["lon"])
        sats.append(x)
    return {"at": when, "here": here and {"lat": here["lat"], "lon": here["lon"]}, "satellites": sats, "heard": heard,
            "alerts": await db.rows(f"SELECT id,at,device,body,lat,lon FROM records WHERE kind='sat.alert' {d} ORDER BY at DESC LIMIT 50", *a),
            "moments": await db.rows(f"SELECT date_trunc('hour',at) AS at, count(*) AS n FROM records WHERE kind='sat.seen' AND at > now()-interval '3 days' {d} GROUP BY 1 ORDER BY 1", *a),
            "fetched": (await db.row("SELECT last,ok,note FROM jobs WHERE name='orbits'"))}


@router.get("/passes")
async def passes(norad: int, lat: float, lon: float, hours: int = 24):
    """When one satellite is above 10 degrees in the coming hours."""
    now = datetime.now(UTC).replace(second=0, microsecond=0)
    o = next((o for o in await orbits(now) if o["norad"] == norad), None)
    if not o:
        return []
    s, out, cur = satrec(o["omm"]), [], None
    for m in range(0, min(hours, 72) * 60, 2):
        t = now + timedelta(minutes=m)
        p = position(s, t)
        if not p:
            break
        az, el = look(p[3], lat, lon)
        if el >= 10:
            cur = cur or {"rise": t, "rise_az": az, "top": t, "el": el}
            if el > cur["el"]:
                cur["top"], cur["el"] = t, el
            cur["set"] = t
        elif cur:
            out.append(cur)
            cur = None
    return out + ([cur] if cur else [])
