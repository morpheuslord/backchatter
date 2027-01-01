"""Made-up but physically sensible orbits, for runs where CelesTrak can't be reached. Runs inside the worker container."""
import asyncio
import csv
import io
from datetime import UTC, datetime

from backchatter import db
from backchatter.worker import store_orbits


def text(name, n, planes, tilt, turns, first):
    out = io.StringIO()
    w = csv.writer(out)
    w.writerow("OBJECT_NAME,OBJECT_ID,EPOCH,MEAN_MOTION,ECCENTRICITY,INCLINATION,RA_OF_ASC_NODE,ARG_OF_PERICENTER,MEAN_ANOMALY,EPHEMERIS_TYPE,CLASSIFICATION_TYPE,NORAD_CAT_ID,ELEMENT_SET_NO,REV_AT_EPOCH,BSTAR,MEAN_MOTION_DOT,MEAN_MOTION_DDOT".split(","))
    for i in range(n):
        w.writerow([name.format(i + 1), "2020-001A", datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%S.000000"), turns, .001, tilt, i % planes * 360 / planes, 0, i * 47 % 360, 0, "U", first + i, 999, 1, 0, 0, 0])
    return out.getvalue()


async def main():
    async with db.lifespan():
        for system, a in {"GPS": ("SAMPLE GPS (PRN {:02d})", 31, 6, 55, 2.0056, 90000), "GLONASS": ("SAMPLE GLONASS {}", 24, 3, 64.8, 2.131, 90100),
                          "Galileo": ("SAMPLE GALILEO {}", 24, 3, 56, 1.7047, 90200), "BeiDou": ("SAMPLE BEIDOU (C{:02d})", 24, 3, 55, 1.8623, 90300)}.items():
            print(system, await store_orbits(system, text(*a)))


asyncio.run(main())
