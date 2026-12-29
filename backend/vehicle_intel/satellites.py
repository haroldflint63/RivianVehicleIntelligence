"""Where the Amazon Leo (Project Kuiper) satellites are, and when one is above a vehicle.

Orbital elements come from CelesTrak. SGP4 turns them into positions, and the rest is geometry:
rotate into Earth-fixed coordinates, then measure direction and distance from the vehicle.

Everything here is *geometric visibility*: is there a satellite above this angle. It says nothing
about whether the satellite is in service, whether anyone may use it, or whether it has capacity.
No public source gives that, so nothing in this project claims it.

Skyfield does the same job but needs NumPy, which is too heavy for a serverless function, so it
is used in the tests to check these results instead.
"""

import csv
import io
import json
import logging
import math
import os
import tempfile
import time
from collections.abc import Callable, Iterable
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta
from functools import lru_cache
from pathlib import Path
from typing import Any

import httpx
from sgp4 import omm
from sgp4.api import Satrec

log = logging.getLogger("vehicle_intel")

CELESTRAK_URL = "https://celestrak.org/NORAD/elements/gp.php"
GROUP = "kuiper"
SNAPSHOT = Path(__file__).resolve().parents[1] / "data" / "kuiper_snapshot.csv"
SNAPSHOT_TAKEN = datetime(2026, 12, 28, tzinfo=UTC)
# CelesTrak publishes every two hours and asks clients to download each update at most once.
REFRESH_S = 2 * 3600
# It also asks clients to stop after any error instead of retrying.
BACKOFF_S = 1800

EARTH_KM = 6378.137
FLATTENING = 1 / 298.257223563
E2 = FLATTENING * (2 - FLATTENING)
EARTH_RAD_S = 7.292115e-5
MU = 398600.4418
LIGHT_KM_S = 299_792.458
DEFAULT_MIN_ELEVATION = 25.0
# The filed orbits are at 590, 610 and 630 km. Lower than this means still climbing, or leaving.
OPERATING_ALTITUDE_KM = (575.0, 645.0)
UNIX_EPOCH_JD = 2440587.5

Vec = tuple[float, float, float]


@dataclass(frozen=True)
class Satellite:
    name: str
    norad_id: int
    epoch: datetime
    elements: dict[str, str]
    record: Satrec
    mean_altitude_km: float

    @property
    def at_operating_altitude(self) -> bool:
        low, high = OPERATING_ALTITUDE_KM
        return low <= self.mean_altitude_km <= high


@dataclass(frozen=True)
class Look:
    """What an observer sees."""

    elevation: float
    azimuth: float
    range_km: float


@dataclass(frozen=True)
class Pass:
    satellite: Satellite
    rise: float  # unix seconds
    peak: float
    set: float
    peak_elevation: float
    starts_before: bool  # already up when the search began
    ends_after: bool  # still up when it ended


class Observer:
    """A point on the ground, with the vectors needed to measure direction from it."""

    def __init__(self, lat: float, lon: float, altitude_m: float = 0.0) -> None:
        self.lat, self.lon = lat, lon
        la, lo = math.radians(lat), math.radians(lon)
        sin_la, cos_la, sin_lo, cos_lo = math.sin(la), math.cos(la), math.sin(lo), math.cos(lo)
        n = EARTH_KM / math.sqrt(1 - E2 * sin_la * sin_la)
        h = altitude_m / 1000
        self.position: Vec = (
            (n + h) * cos_la * cos_lo,
            (n + h) * cos_la * sin_lo,
            (n * (1 - E2) + h) * sin_la,
        )
        self._east: Vec = (-sin_lo, cos_lo, 0.0)
        self._north: Vec = (-sin_la * cos_lo, -sin_la * sin_lo, cos_la)
        self._up: Vec = (cos_la * cos_lo, cos_la * sin_lo, sin_la)

    def look(self, p: Vec) -> Look:
        d = (p[0] - self.position[0], p[1] - self.position[1], p[2] - self.position[2])
        range_km = math.sqrt(_dot(d, d))
        up = _dot(d, self._up) / range_km
        azimuth = math.degrees(math.atan2(_dot(d, self._east), _dot(d, self._north))) % 360
        return Look(math.degrees(math.asin(max(-1.0, min(1.0, up)))), azimuth, range_km)

    def elevation(self, p: Vec) -> float:
        x, y, z = (p[i] - self.position[i] for i in range(3))
        up = x * self._up[0] + y * self._up[1] + z * self._up[2]
        return math.degrees(math.asin(up / math.sqrt(x * x + y * y + z * z)))


def _dot(a: Vec, b: Vec) -> float:
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]


def sidereal_angle(unix: float) -> float:
    """Greenwich mean sidereal time (IAU 1982), in radians. Treats UTC as UT1: under 0.5 km."""
    days = unix / 86400 + UNIX_EPOCH_JD - 2451545.0
    t = days / 36525
    seconds = 67310.54841 + (876600 * 3600 + 8640184.812866) * t + 0.093104 * t * t
    return math.radians(seconds % 86400 / 240)


def position(sat: Satellite, unix: float) -> Vec | None:
    """Earth-fixed position in km, or None if the orbit cannot be propagated."""
    error, r, _ = sat.record.sgp4(UNIX_EPOCH_JD, unix / 86400)
    if error:
        return None
    a = sidereal_angle(unix)
    c, s = math.cos(a), math.sin(a)
    return (c * r[0] + s * r[1], -s * r[0] + c * r[1], r[2])


def speed_km_s(sat: Satellite, unix: float) -> float:
    """Speed along the orbit, not relative to the turning ground."""
    _, _, v = sat.record.sgp4(UNIX_EPOCH_JD, unix / 86400)
    return math.sqrt(v[0] ** 2 + v[1] ** 2 + v[2] ** 2)


def ground_point(p: Vec) -> tuple[float, float, float]:
    """Latitude, longitude and altitude in km on the WGS84 ellipsoid."""
    across = math.hypot(p[0], p[1])
    lat = math.atan2(p[2], across * (1 - E2))
    n = EARTH_KM
    for _ in range(4):
        n = EARTH_KM / math.sqrt(1 - E2 * math.sin(lat) ** 2)
        lat = math.atan2(p[2] + n * E2 * math.sin(lat), across)
    altitude = across / math.cos(lat) - n if abs(lat) < 1.4 else p[2] / math.sin(lat) - n * (1 - E2)
    return math.degrees(lat), math.degrees(math.atan2(p[1], p[0])), altitude


def parse_elements(text: str) -> list[Satellite]:
    """Reads CelesTrak's CSV. Raises ValueError if it is not orbital data."""
    out = []
    for row in csv.DictReader(io.StringIO(text)):
        try:
            record = Satrec()
            omm.initialize(record, row)
            motion = float(row["MEAN_MOTION"]) * 2 * math.pi / 86400
            out.append(
                Satellite(
                    row["OBJECT_NAME"],
                    int(row["NORAD_CAT_ID"]),
                    datetime.fromisoformat(row["EPOCH"]).replace(tzinfo=UTC),
                    row,
                    record,
                    (MU / motion**2) ** (1 / 3) - EARTH_KM,
                )
            )
        except (KeyError, TypeError, ValueError) as exc:
            raise ValueError("not orbital elements in CSV form") from exc
    if not out:
        raise ValueError("no satellites")
    return out


@lru_cache(maxsize=1)
def snapshot() -> list[Satellite]:
    """Elements saved in the repository. Used when CelesTrak is unreachable, and for every
    simulated mission, so that a mission replays identically."""
    return parse_elements(SNAPSHOT.read_text())


@dataclass(frozen=True)
class Constellation:
    satellites: list[Satellite]
    source: str  # live: just fetched. cached: fetched earlier. snapshot: saved in the repository.
    fetched_at: float

    @property
    def newest(self) -> datetime:
        return max(s.epoch for s in self.satellites)

    def freshness(self, now: float) -> dict[str, Any]:
        ages = sorted((now - s.epoch.timestamp()) / 3600 for s in self.satellites)
        median = ages[len(ages) // 2]
        return {
            "source": self.source,
            "provider": "CelesTrak",
            "fetched_at": _iso(self.fetched_at),
            "newest_elements": self.newest.isoformat(),
            "median_age_hours": round(median, 1),
            # SGP4 drifts by roughly 1 to 3 km a day, faster for satellites that are manoeuvring.
            "quality": "good" if median < 72 else "aging" if median < 336 else "stale",
        }


class ConstellationSource:
    """Keeps orbital elements fresh without wearing out CelesTrak's welcome.

    At most one download per published update, no retry after an error, and a file cache so that
    restarts do not trigger new downloads. In production many server instances exist at once, so
    they read this site's own CDN-cached copy (`mirror`) and only that one goes to CelesTrak.
    """

    def __init__(
        self,
        client: httpx.AsyncClient,
        mirror: str | None = None,
        cache_file: Path | None = None,
        clock: Callable[[], float] = time.time,
    ) -> None:
        self._http, self._mirror, self._clock = client, mirror, clock
        self._file = cache_file or Path(tempfile.gettempdir()) / "vehicle-intel-kuiper.csv"
        self._held: Constellation | None = None
        self._not_before = 0.0

    async def get(self, direct: bool = False) -> Constellation:
        now = self._clock()
        if self._held and now - self._held.fetched_at < REFRESH_S:
            return Constellation(self._held.satellites, "cached", self._held.fetched_at)
        if self._held is None and (saved := self._from_file(now)):
            self._held = saved
            return saved
        if now >= self._not_before:
            use_mirror = self._mirror and not direct
            try:
                text = await (self._from_mirror() if use_mirror else self._from_celestrak())
                self._held = Constellation(parse_elements(text), "live", now)
                self._save(text)
                return self._held
            except (httpx.HTTPError, ValueError, KeyError) as exc:
                self._not_before = now + BACKOFF_S
                log.warning("satellite elements: %s", type(exc).__name__)
        if self._held:  # old elements beat much older ones
            return Constellation(self._held.satellites, "cached", self._held.fetched_at)
        return saved_constellation()

    async def _from_celestrak(self) -> str:
        r = await self._http.get(CELESTRAK_URL, params={"GROUP": GROUP, "FORMAT": "csv"})
        r.raise_for_status()
        return r.text

    async def _from_mirror(self) -> str:
        r = await self._http.get(f"https://{self._mirror}/api/satellites/elements")
        r.raise_for_status()
        data = r.json()
        if data["freshness"]["source"] == "snapshot":
            raise ValueError("the mirror has no live data either")
        return str(data["csv"])

    def _from_file(self, now: float) -> Constellation | None:
        try:
            saved_at = self._file.stat().st_mtime
            if not 0 <= now - saved_at < REFRESH_S:
                return None
            return Constellation(parse_elements(self._file.read_text()), "cached", saved_at)
        except (OSError, ValueError):
            return None

    def _save(self, text: str) -> None:
        try:
            part = self._file.with_suffix(f".{os.getpid()}")
            part.write_text(text)
            part.replace(self._file)
        except OSError:  # a read-only disk only costs us the cache
            log.info("satellite cache is not writable")


def to_csv(satellites: Iterable[Satellite]) -> str:
    rows = [s.elements for s in satellites]
    out = io.StringIO()
    writer = csv.DictWriter(out, fieldnames=list(rows[0]), lineterminator="\n")
    writer.writeheader()
    writer.writerows(rows)
    return out.getvalue()


def in_view(
    satellites: list[Satellite], where: Observer, unix: float, min_elevation: float
) -> list[tuple[Satellite, Look, Vec]]:
    """Satellites above the given angle, highest first."""
    found = []
    for sat in satellites:
        p = position(sat, unix)
        if p and (look := where.look(p)).elevation >= min_elevation:
            found.append((sat, look, p))
    return sorted(found, key=lambda f: -f[1].elevation)


def _crossing(up: Callable[[float], bool], a: float, b: float) -> float:
    """When `up` changes between a and b, to a tenth of a second."""
    start = up(a)
    while b - a > 0.1:
        mid = (a + b) / 2
        if up(mid) == start:
            a = mid
        else:
            b = mid
    return (a + b) / 2


def passes(
    satellites: list[Satellite],
    where: Observer,
    start: float,
    end: float,
    min_elevation: float = DEFAULT_MIN_ELEVATION,
) -> list[Pass]:
    """Every period during which a satellite is above the given angle, in order of rising.

    Most satellites are far away most of the time, so instead of sampling evenly this works out
    how long each one needs, at orbital speed, before it could possibly be in view, and skips it.
    """
    out: list[Pass] = []
    here = where.position
    distance = math.sqrt(_dot(here, here))
    for sat in satellites:

        def elevation(t: float, sat: Satellite = sat) -> float:
            p = position(sat, t)
            return where.elevation(p) if p else -90.0

        def up(t: float, elevation: Callable[[float], float] = elevation) -> bool:
            return elevation(t) >= min_elevation

        orbit = EARTH_KM + sat.mean_altitude_km + 25  # a little extra for orbit shape
        reach = math.acos(EARTH_KM / orbit * math.cos(math.radians(min_elevation)))
        reach = reach - math.radians(min_elevation) + 0.01
        rate = math.sqrt(MU / (orbit - 60) ** 3) + EARTH_RAD_S  # fastest the angle can close
        t, rise = start, None
        while t < end:
            p = position(sat, t)
            if p is None:
                break
            angle = math.acos(max(-1.0, min(1.0, _dot(p, here) / math.sqrt(_dot(p, p)) / distance)))
            if rise is None and angle > reach:
                t += max(2.0, (angle - reach) / rate)
                continue
            above = where.elevation(p) >= min_elevation
            if above and rise is None:
                rise = start if t == start else _crossing(up, max(start, t - 10), t)
            elif not above and rise is not None:
                out.append(_finish(sat, elevation, rise, _crossing(up, t - 10, t), start, end))
                rise = None
            t += 10
        if rise is not None:
            out.append(_finish(sat, elevation, rise, end, start, end))
    return sorted(out, key=lambda p: p.rise)


def _finish(
    sat: Satellite,
    elevation: Callable[[float], float],
    rise: float,
    set_: float,
    start: float,
    end: float,
) -> Pass:
    a, b = rise, set_
    while b - a > 0.5:  # elevation has a single peak during a pass
        third = (b - a) / 3
        if elevation(a + third) < elevation(b - third):
            a += third
        else:
            b -= third
    peak = (a + b) / 2
    return Pass(sat, rise, peak, set_, elevation(peak), rise <= start, set_ >= end)


def gaps(found: list[Pass], start: float, end: float) -> list[tuple[float, float]]:
    """Periods with no satellite above the angle."""
    out, covered = [], start
    for p in sorted(found, key=lambda p: p.rise):
        if p.rise - covered > 0.5:
            out.append((covered, p.rise))
        covered = max(covered, p.set)
    if end - covered > 0.5:
        out.append((covered, end))
    return out


def outlook(
    group: Constellation,
    lat: float,
    lon: float,
    start: float,
    hours: float,
    min_elevation: float,
    altitude_m: float = 0.0,
) -> dict[str, Any]:
    """Everything the Satellite page and the copilot need for one place."""
    where = Observer(lat, lon, altitude_m)
    end = start + hours * 3600
    usable = [s for s in group.satellites if s.at_operating_altitude]
    found = passes(usable, where, start, end, min_elevation)
    empty = gaps(found, start, end)
    now = in_view(usable, where, start, min_elevation)
    covered = 1 - sum(b - a for a, b in empty) / (end - start)
    next_gap = next((g for g in empty if g[0] > start or not now), None)
    return {
        "lat": lat,
        "lon": lon,
        "min_elevation": min_elevation,
        "start": _iso(start),
        "hours": hours,
        "tracked": len(group.satellites),
        "at_operating_altitude": len(usable),
        "in_view": [describe(s, look, p, start) for s, look, p in now],
        "covered_share": round(covered, 4),
        "next_gap": _gap(next_gap) if next_gap else None,
        "gaps": [_gap(g) for g in empty],
        "passes": [
            {
                "name": p.satellite.name,
                "norad_id": p.satellite.norad_id,
                "rise": _iso(p.rise),
                "peak": _iso(p.peak),
                "set": _iso(p.set),
                "minutes": round((p.set - p.rise) / 60, 1),
                "peak_elevation": round(p.peak_elevation, 1),
                "starts_before": p.starts_before,
                "ends_after": p.ends_after,
            }
            for p in found
        ],
        "freshness": group.freshness(start),
    }


def describe(sat: Satellite, look: Look, p: Vec, unix: float) -> dict[str, Any]:
    lat, lon, altitude = ground_point(p)
    return {
        "name": sat.name,
        "norad_id": sat.norad_id,
        "elevation": round(look.elevation, 1),
        "azimuth": round(look.azimuth, 1),
        "range_km": round(look.range_km),
        "lat": round(lat, 2),
        "lon": round(lon, 2),
        "altitude_km": round(altitude),
        "speed_km_s": round(speed_km_s(sat, unix), 2),
        "elements_age_hours": round((unix - sat.epoch.timestamp()) / 3600, 1),
    }


def _gap(g: tuple[float, float]) -> dict[str, Any]:
    return {"start": _iso(g[0]), "end": _iso(g[1]), "seconds": round(g[1] - g[0])}


def _iso(unix: float) -> str:
    at = datetime.fromtimestamp(unix, UTC) + timedelta(milliseconds=500)
    return at.replace(microsecond=0).isoformat().replace("+00:00", "Z")


def saved_constellation() -> Constellation:
    return Constellation(snapshot(), "snapshot", SNAPSHOT_TAKEN.timestamp())


def elements_payload(group: Constellation, now: float) -> str:
    return json.dumps(
        {"freshness": group.freshness(now), "csv": to_csv(group.satellites)},
        separators=(",", ":"),
    )
