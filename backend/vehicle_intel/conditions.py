"""What a route is like besides its energy: weather alerts, closures, and staying connected.

Three kinds of information, never mixed up in the result:

* live: weather alerts from the National Weather Service, lane closures from Caltrans;
* calculated: which satellites are above the route when the truck gets there;
* estimated: where cellular may be weak. No free service publishes carrier coverage, so this is
  a rough guess from how remote and how hilly the road is. It is labelled as a guess.
"""

import asyncio
import math
import statistics
import time
from collections.abc import Awaitable
from dataclasses import dataclass
from itertools import pairwise
from typing import Any

from .providers import Providers, TtlCache, UpstreamError
from .satellites import DEFAULT_MIN_ELEVATION, Constellation, Observer, in_view

Point = tuple[float, float]
SAMPLES = 60
WEAK = 0.3
NEAR_ROAD_M = 250.0
TIMEOUT_S = 9.0
SEVERITIES = ("Extreme", "Severe", "Moderate")

# Rough bounds of the 12 Caltrans districts: south, north, west, east. They overlap on purpose.
DISTRICTS: dict[int, tuple[float, float, float, float]] = {
    1: (38.8, 42.1, -124.6, -122.4),
    2: (39.7, 42.1, -123.1, -119.9),
    3: (38.0, 40.2, -122.4, -119.9),
    4: (36.9, 38.9, -123.6, -121.2),
    5: (34.4, 37.3, -122.3, -119.4),
    6: (34.8, 37.6, -120.9, -117.6),
    7: (33.7, 34.95, -119.5, -117.6),
    8: (33.4, 35.85, -117.8, -114.1),
    9: (34.8, 38.7, -119.7, -115.6),
    10: (36.7, 38.95, -121.6, -119.2),
    11: (32.5, 33.5, -117.6, -114.4),
    12: (33.35, 33.95, -118.15, -117.4),
}


@dataclass(frozen=True)
class Closure:
    a: Point
    b: Point
    direction: str
    route: str
    near: str
    work: str
    full: bool
    lanes: str


def metres(a: Point, b: Point) -> float:
    x = math.radians(b[1] - a[1]) * math.cos(math.radians((a[0] + b[0]) / 2))
    return math.hypot(x, math.radians(b[0] - a[0])) * 6_371_000


def thin(points: list[Point], n: int) -> list[int]:
    """Up to n indexes spread evenly, always with both ends."""
    if len(points) <= n:
        return list(range(len(points)))
    return [round(i * (len(points) - 1) / (n - 1)) for i in range(n)]


# --- weather alerts ---------------------------------------------------------------------------


def _areas(text: str) -> str:
    names = list(dict.fromkeys(n.strip() for n in text.split(";") if n.strip()))
    more = len(names) - 3
    return ", ".join(names[:3]) + (f" and {more} more" if more > 0 else "")


def read_alerts(payload: Any) -> list[dict[str, Any]]:
    out = []
    for f in payload.get("features", []):
        p = f["properties"]
        if p.get("severity") in SEVERITIES and p.get("status") == "Actual":
            out.append(
                {
                    "id": p["id"],
                    "event": p["event"],
                    "severity": p["severity"],
                    "headline": p.get("headline") or p["event"],
                    "area": _areas(str(p.get("areaDesc") or "")),
                    "ends": p.get("ends") or p.get("expires"),
                }
            )
    return out


async def weather_alerts(providers: Providers, points: list[Point]) -> list[dict[str, Any]]:
    """Asked point by point, because many alerts name a zone and carry no outline to test."""
    where = [points[i] for i in thin(points, 6)]
    found = await asyncio.gather(
        *(
            providers.fetch(
                "Weather alerts",
                "https://api.weather.gov/alerts/active",
                {"point": f"{p[0]:.2f},{p[1]:.2f}"},
            )
            for p in where
        )
    )
    unique = {a["id"]: a for payload in found for a in read_alerts(payload)}
    return sorted(unique.values(), key=lambda a: SEVERITIES.index(a["severity"]))[:8]


# --- closures ---------------------------------------------------------------------------------

_closures = TtlCache(ttl_s=600, size=12)


def read_closures(payload: Any, now: float) -> list[Closure]:
    """Closures that have started and not ended, on the road itself rather than its ramps."""
    out = []
    for row in payload.get("data", []):
        try:
            place, c = row["lcs"]["location"], row["lcs"]["closure"]
            begin, end = place["begin"], place["end"]
            times = c["closureTimestamp"]
            open_ended = times["isClosureEndIndefinite"] == "true"
            if (
                c["code1097"]["isCode1097"] != "true"
                or c["code1098"]["isCode1098"] == "true"
                or c["facility"] != "Mainline"
                or (not open_ended and float(times["closureEndEpoch"]) < now)
            ):
                continue
            out.append(
                Closure(
                    (float(begin["beginLatitude"]), float(begin["beginLongitude"])),
                    (float(end["endLatitude"]), float(end["endLongitude"])),
                    place["travelFlowDirection"],
                    begin["beginRoute"],
                    begin["beginNearbyPlace"],
                    c["typeOfWork"],
                    c["typeOfClosure"] == "Full",
                    c["lanesClosed"],
                )
            )
        except (KeyError, TypeError, ValueError):
            continue  # one unreadable row should not hide the rest
    return out


HEADINGS = {"North": 0.0, "East": 90.0, "South": 180.0, "West": 270.0}


def on_route(c: Closure, points: list[Point]) -> bool:
    """Close to the route at some point, and for traffic going our way."""
    for a, b in pairwise(points):
        length = metres(a, b) or 1.0
        for end in (c.a, c.b):
            if min(metres(a, end), metres(b, end)) > length + NEAR_ROAD_M:
                continue
            k = math.cos(math.radians(end[0]))
            ax, ay = (a[1] - end[1]) * k * 111_320, (a[0] - end[0]) * 111_320
            bx, by = (b[1] - end[1]) * k * 111_320, (b[0] - end[0]) * 111_320
            dx, dy = bx - ax, by - ay
            f = max(0.0, min(1.0, -(ax * dx + ay * dy) / ((dx * dx + dy * dy) or 1.0)))
            if math.hypot(ax + f * dx, ay + f * dy) > NEAR_ROAD_M:
                continue
            want = HEADINGS.get(c.direction)
            ours = math.degrees(math.atan2(dx, dy)) % 360
            if want is None or abs((ours - want + 180) % 360 - 180) <= 100:
                return True
    return False


async def closures(providers: Providers, points: list[Point]) -> dict[str, Any] | None:
    """None outside California, where this source has nothing to say."""
    some = [points[i] for i in thin(points, 40)]
    districts = [
        d
        for d, (s, n, w, e) in DISTRICTS.items()
        if sum(s <= p[0] <= n and w <= p[1] <= e for p in some) >= 2
    ]
    if not districts:
        return None

    async def one(d: int) -> list[Closure]:
        if (hit := _closures.get(str(d))) is not None:
            cached: list[Closure] = hit
            return cached
        url = f"https://cwwp2.dot.ca.gov/data/d{d}/lcs/lcsStatusD{d:02d}.json"
        payload = await providers.fetch("Caltrans", url, {}, keep=False)
        found = await asyncio.to_thread(read_closures, payload, time.time())
        _closures.put(str(d), found)
        return found

    lists = await asyncio.gather(*(one(d) for d in districts))
    unique = dict.fromkeys(c for found in lists for c in found)  # districts overlap
    hits = [c for c in unique if on_route(c, points)]
    hits.sort(key=lambda c: not c.full)
    return {
        "count": len(hits),
        "full": sum(c.full for c in hits),
        "items": [
            {
                "route": c.route,
                "near": c.near,
                "work": c.work,
                "full": c.full,
                "lanes": c.lanes,
                "lat": c.a[0],
                "lon": c.a[1],
            }
            for c in hits[:8]
        ],
    }


# --- staying connected ------------------------------------------------------------------------


def cellular_guess(
    points: list[Point], heights: list[float], sites: list[Point]
) -> list[tuple[int, float]]:
    """0 to 1 for sampled points. Fast chargers stand in for towns, and towns for cell towers."""
    south, north = min(p[0] for p in points) - 1, max(p[0] for p in points) + 1
    west, east = min(p[1] for p in points) - 1, max(p[1] for p in points) + 1
    near = [s for s in sites if south <= s[0] <= north and west <= s[1] <= east]
    out = []
    for i in thin(points, SAMPLES):
        km = min((metres(points[i], s) for s in near), default=1e6) / 1000
        around = heights[max(0, i - 4) : i + 5]
        hilly = statistics.pstdev(around) if len(around) > 1 else 0.0
        out.append((i, math.exp(-((km / 32) ** 1.6)) * (1 - 0.5 * min(1.0, hilly / 250))))
    return out


def connectivity(
    points: list[Point],
    hours: list[float],
    heights: list[float],
    sites: list[Point],
    group: Constellation,
    depart: float,
) -> dict[str, Any]:
    """Connection along one route. `hours` is when the truck reaches each point."""
    usable = [s for s in group.satellites if s.at_operating_altitude]
    rows = []
    for i, cell in cellular_guess(points, heights, sites):
        when = depart + hours[i] * 3600
        up = len(in_view(usable, Observer(*points[i]), when, DEFAULT_MIN_ELEVATION))
        rows.append((i, cell, up))
    total = hours[-1] * 60
    weak = no_satellite = both = 0.0
    for (i, cell, up), (j, _, _) in pairwise(rows):
        minutes = (hours[j] - hours[i]) * 60
        weak += minutes * (cell < WEAK)
        no_satellite += minutes * (up == 0)
        both += minutes * (cell < WEAK and up == 0)
    return {
        "score": round(sum(max(c, 0.9 if up else 0.0) for _, c, up in rows) / len(rows), 3),
        "cellular_score": round(sum(c for _, c, _ in rows) / len(rows), 3),
        "weak_cellular_minutes": round(weak),
        "no_satellite_minutes": round(no_satellite),
        "offline_minutes": round(both),
        "satellite_share": round(1 - no_satellite / total, 3) if total else 0.0,
        "zones": [
            {
                "lat": round(points[i][0], 4),
                "lon": round(points[i][1], 4),
                "cellular": round(cell, 2),
                "satellites": up,
            }
            for i, cell, up in rows
        ],
    }


async def or_unavailable(work: Awaitable[Any]) -> tuple[str, Any]:
    """A slow or broken extra must never cost the driver the route itself."""
    try:
        return "live", await asyncio.wait_for(work, TIMEOUT_S)
    except (UpstreamError, TimeoutError, KeyError, TypeError, ValueError):
        return "unavailable", None
