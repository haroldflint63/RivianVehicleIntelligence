"""Physics-based trip planning with charge stops and honest uncertainty.

1. Cut the route into intervals and work out the energy each needs from real speed,
   elevation, temperature and wind.
2. Repeat that a few hundred times with the unknowns nudged (drag, tires, speed, wind,
   heater), which gives a spread instead of a single guess.
3. Choose charge stops by dynamic programming so total time is lowest while the truck still
   reaches each stop above the reserve in a pessimistic (90th percentile) run.
"""

import asyncio
import bisect
import gzip
import json
import math
import random
import time
from dataclasses import dataclass, field, replace
from functools import lru_cache
from itertools import accumulate, pairwise
from pathlib import Path
from typing import Any

from . import conditions, physics
from .providers import NotFoundError, Place, Providers, Route, Weather
from .satellites import Constellation
from .spec import R1T_LIKE

DATA = Path(__file__).resolve().parents[1] / "data" / "dc_fast_chargers.json.gz"
MAX_CHARGE = 0.90
STOP_OVERHEAD_MIN = 6.0  # leaving the highway, parking, plugging in
DRAWS = 300
EFFICIENT_PACE = 0.9
PRICE_PER_KWH = 0.48  # assumed US average for fast charging. Networks do not publish an open feed.


@dataclass(frozen=True)
class Interval:
    distance_m: float
    speed: float
    grade: float
    temp_c: float
    elevation_m: float
    headwind: float


@dataclass(frozen=True)
class Unknowns:
    """Multipliers and offsets for what we cannot know before the drive."""

    drag: float = 1.0
    rolling: float = 1.0
    speed: float = 1.0
    aux: float = 1.0
    wind_offset: float = 0.0

    @staticmethod
    def draw(rng: random.Random) -> "Unknowns":
        return Unknowns(
            drag=rng.gauss(1.0, 0.06),
            rolling=rng.gauss(1.0, 0.06),
            speed=rng.gauss(1.0, 0.04),
            aux=max(0.3, rng.gauss(1.0, 0.25)),
            wind_offset=rng.gauss(0.0, 1.5),
        )


@dataclass(frozen=True)
class Station:
    lat: float
    lon: float
    kw: float
    ports: int
    name: str
    network: str
    city: str


@dataclass(frozen=True)
class Candidate:
    station: Station
    at_m: float
    detour_m: float  # one way


@dataclass(frozen=True)
class Stop:
    candidate: Candidate
    arrive_soc: float
    depart_soc: float
    minutes: float


@lru_cache(maxsize=1)
def load_stations() -> tuple[str, list[Station]]:
    raw = json.loads(gzip.decompress(DATA.read_bytes()))
    return raw["updated"], [Station(*row) for row in raw["stations"]]


def haversine_m(a: tuple[float, float], b: tuple[float, float]) -> float:
    la, lb = math.radians(a[0]), math.radians(b[0])
    h = (
        math.sin((lb - la) / 2) ** 2
        + math.cos(la) * math.cos(lb) * math.sin(math.radians(b[1] - a[1]) / 2) ** 2
    )
    return 2 * 6_371_000 * math.asin(math.sqrt(h))


def bearing_deg(a: tuple[float, float], b: tuple[float, float]) -> float:
    la, lb, dl = math.radians(a[0]), math.radians(b[0]), math.radians(b[1] - a[1])
    y = math.sin(dl) * math.cos(lb)
    x = math.cos(la) * math.sin(lb) - math.sin(la) * math.cos(lb) * math.cos(dl)
    return math.degrees(math.atan2(y, x)) % 360


def resample(route: Route) -> tuple[list[tuple[float, float]], list[float], list[float]]:
    """Evenly spaced points along the route, their positions, and the speed between them."""
    along = [0.0, *accumulate(route.distances_m)]
    seconds = [
        0.0,
        *accumulate(
            d / max(v, 1.0) for d, v in zip(route.distances_m, route.speeds_mps, strict=True)
        ),
    ]
    total = along[-1]
    n = max(10, min(299, int(total / 1500)))
    points, marks, clock = [], [], []
    for k in range(n + 1):
        at = total * k / n
        i = min(max(bisect.bisect_right(along, at) - 1, 0), len(along) - 2)
        gap = along[i + 1] - along[i]
        f = (at - along[i]) / gap if gap > 0 else 0.0
        p, q = route.points[i], route.points[i + 1]
        points.append((p[0] + (q[0] - p[0]) * f, p[1] + (q[1] - p[1]) * f))
        marks.append(at)
        clock.append(seconds[i] + (seconds[i + 1] - seconds[i]) * f)
    step = total / n
    return points, marks, [step / max(t2 - t1, 0.1) for t1, t2 in pairwise(clock)]


def smooth(values: list[float], radius: int = 1) -> list[float]:
    """Takes the edge off terrain data, which ignores bridges and tunnels."""
    return [
        sum(window) / len(window)
        for i in range(len(values))
        if (window := values[max(0, i - radius) : i + radius + 1])
    ]


def build_intervals(
    points: list[tuple[float, float]],
    marks: list[float],
    speeds: list[float],
    elevations: list[float],
    weather: list[Weather],
) -> list[Interval]:
    heights = smooth(elevations)
    out = []
    for i, speed in enumerate(speeds):
        dist = marks[i + 1] - marks[i]
        w = weather[min(len(weather) - 1, round(i / max(1, len(speeds) - 1) * (len(weather) - 1)))]
        angle = math.radians(w.wind_from_deg - bearing_deg(points[i], points[i + 1]))
        # Forecast wind is for 10 m up; at bumper height it is closer to 60% of that.
        headwind = 0.6 * w.wind_mps * math.cos(angle)
        grade = max(-0.12, min(0.12, (heights[i + 1] - heights[i]) / dist))
        out.append(Interval(dist, speed, grade, w.temp_c, max(0.0, heights[i]), headwind))
    return out


def interval_kwh(leg: Interval, u: Unknowns) -> float:
    speed = leg.speed * u.speed
    load = physics.road_load(
        R1T_LIKE,
        speed,
        grade=leg.grade,
        temp_c=leg.temp_c,
        elevation_m=leg.elevation_m,
        headwind=leg.headwind + u.wind_offset,
    )
    wheel = (load.aero * u.drag + load.rolling * u.rolling + load.grade) * speed
    aux = R1T_LIKE.base_aux_w + physics.hvac_power(leg.temp_c) * u.aux
    return physics.battery_power(R1T_LIKE, wheel, aux) * leg.distance_m / speed / 3.6e6


def cumulative_kwh(intervals: list[Interval], u: Unknowns) -> list[float]:
    return [0.0, *accumulate(interval_kwh(leg, u) for leg in intervals)]


def charge_power_kw(soc: float) -> float:
    """Assumed fast-charge curve: flat to 40%, then tapering."""
    curve = [(0.0, 200.0), (0.4, 200.0), (0.6, 130.0), (0.8, 60.0), (1.0, 15.0)]
    for (s0, p0), (s1, p1) in pairwise(curve):
        if soc <= s1:
            return p0 + (p1 - p0) * (soc - s0) / (s1 - s0)
    return 15.0


@lru_cache(maxsize=512)
def _charge_table(station_kw: float) -> tuple[float, ...]:
    """Minutes to charge from empty to each whole percent."""
    step = R1T_LIKE.usable_kwh / 100
    return (
        0.0,
        *accumulate(
            step / min(charge_power_kw((p + 0.5) / 100), station_kw) * 60 for p in range(100)
        ),
    )


def charge_minutes(start: float, end: float, station_kw: float) -> float:
    table = _charge_table(station_kw)

    def at(soc: float) -> float:
        x = min(max(soc, 0.0), 1.0) * 100
        i = min(int(x), 99)
        return table[i] + (table[i + 1] - table[i]) * (x - i)

    return max(0.0, at(end) - at(start))


def find_candidates(
    points: list[tuple[float, float]],
    marks: list[float],
    stations: list[Station],
    max_detour_m: float = 5_000.0,
    max_count: int = 45,
) -> list[Candidate]:
    """Good chargers near the route: the best one in each stretch of road."""
    pad = 0.08
    south, north = min(p[0] for p in points) - pad, max(p[0] for p in points) + pad
    west, east = min(p[1] for p in points) - pad, max(p[1] for p in points) + pad
    total = marks[-1]
    stretch = max(8_000.0, total / max_count)
    best: dict[int, tuple[float, Candidate]] = {}
    for s in stations:
        if not (south <= s.lat <= north and west <= s.lon <= east):
            continue
        dist, at = min(
            (segment_distance_m((s.lat, s.lon), points[i], points[i + 1], marks[i], marks[i + 1]))
            for i in range(len(points) - 1)
        )
        if dist > max_detour_m:
            continue
        c = Candidate(s, at, dist)
        # Prefer power up to what the truck can use, several plugs and a short detour.
        score = min(s.kw, 200.0) + min(s.ports, 8) * 6 - dist / 100
        bin_ = int(at / stretch)
        if bin_ not in best or score > best[bin_][0]:
            best[bin_] = (score, c)
    return sorted((c for _, c in best.values()), key=lambda c: c.at_m)


def segment_distance_m(
    p: tuple[float, float], a: tuple[float, float], b: tuple[float, float], at_a: float, at_b: float
) -> tuple[float, float]:
    """Distance from p to segment ab on a local flat projection, and where along the route."""
    kx = 111_320 * math.cos(math.radians(p[0]))
    ky = 110_540
    ax, ay = (a[1] - p[1]) * kx, (a[0] - p[0]) * ky
    bx, by = (b[1] - p[1]) * kx, (b[0] - p[0]) * ky
    dx, dy = bx - ax, by - ay
    length2 = dx * dx + dy * dy
    f = 0.0 if length2 == 0 else max(0.0, min(1.0, -(ax * dx + ay * dy) / length2))
    return math.hypot(ax + f * dx, ay + f * dy), at_a + (at_b - at_a) * f


def interpolate(marks: list[float], values: list[float], at: float) -> float:
    i = min(max(bisect.bisect_right(marks, at) - 1, 0), len(marks) - 2)
    f = (at - marks[i]) / (marks[i + 1] - marks[i])
    return values[i] + (values[i + 1] - values[i]) * f


def detour_kwh(c: Candidate) -> float:
    return c.detour_m * 1.3 / physics.M_PER_MI * 0.45


def choose_stops(
    marks: list[float],
    planning_kwh: list[float],
    candidates: list[Candidate],
    start_soc: float,
    reserve: float,
    stop_cost_min: float = 0.0,
) -> list[Stop] | None:
    """Fastest feasible set of stops, or None if the trip cannot be done.

    Works forward along the route. A state is (charger, arrival charge rounded down to a
    whole percent); rounding down keeps every plan on the safe side. `stop_cost_min` is an extra
    penalty per stop, for people who would rather wait longer once than stop twice.
    """
    pack = R1T_LIKE.usable_kwh
    total = marks[-1]
    energy = [interpolate(marks, planning_kwh, c.at_m) for c in candidates]
    end_energy = planning_kwh[-1]

    def leg_ok(start: float, soc: float, i: int, j: int | None) -> float | None:
        """Charge left after driving from charger i (-1 = origin) to j (None = destination)."""
        used = (end_energy if j is None else energy[j] + detour_kwh(candidates[j])) - start
        if i >= 0:
            used += detour_kwh(candidates[i])
        left = soc - used / pack
        return left if left >= reserve else None

    if leg_ok(0.0, start_soc, -1, None) is not None:
        return []

    State = tuple[int, int]
    cost: dict[State, float] = {}
    came: dict[State, tuple[State | None, float]] = {}
    for j in range(len(candidates)):
        if (left := leg_ok(0.0, start_soc, -1, j)) is not None:
            state = (j, int(left * 100))
            cost[state] = 2 * candidates[j].detour_m * 1.3 / 13.4 / 60
            came[state] = (None, start_soc)

    best_end: tuple[float, State, float] | None = None
    for i, c in enumerate(candidates):
        for state in sorted(s for s in cost if s[0] == i):
            arrive = state[1] / 100
            for target in range(20, int(MAX_CHARGE * 100) + 1, 5):
                depart = target / 100
                if depart <= arrive:
                    continue
                now = cost[state] + STOP_OVERHEAD_MIN + stop_cost_min
                now += charge_minutes(arrive, depart, c.station.kw)
                if (best_end is None or now < best_end[0]) and leg_ok(
                    energy[i], depart, i, None
                ) is not None:
                    best_end = (now, state, depart)
                for j in range(i + 1, len(candidates)):
                    left = leg_ok(energy[i], depart, i, j)
                    if left is None:
                        continue
                    nxt = (j, int(left * 100))
                    extra = now + 2 * candidates[j].detour_m * 1.3 / 13.4 / 60
                    if extra < cost.get(nxt, math.inf):
                        cost[nxt] = extra
                        came[nxt] = (state, depart)

    if best_end is None or total <= 0:
        return None
    stops: list[Stop] = []
    at: State | None = best_end[1]
    depart = best_end[2]
    while at is not None:
        c = candidates[at[0]]
        arrive = at[1] / 100
        stops.append(Stop(c, arrive, depart, charge_minutes(arrive, depart, c.station.kw)))
        at, depart = came[at]
    return stops[::-1]


def simulate_plan(
    marks: list[float], kwh: list[float], stops: list[Stop], start_soc: float
) -> tuple[list[float], list[float]]:
    """Charge at every mark, and on arrival at each stop and the destination.

    Leaves every stop at the planned charge, whatever it arrived with.
    """
    pack = R1T_LIKE.usable_kwh
    socs: list[float] = []
    arrivals: list[float] = []
    base_soc, base_kwh, extra, k = start_soc, 0.0, 0.0, 0
    for mark, used in zip(marks, kwh, strict=True):
        while k < len(stops) and stops[k].candidate.at_m <= mark:
            c = stops[k].candidate
            here = interpolate(marks, kwh, c.at_m)
            arrivals.append(base_soc - (here - base_kwh + extra + detour_kwh(c)) / pack)
            base_soc, base_kwh, extra = max(stops[k].depart_soc, arrivals[-1]), here, detour_kwh(c)
            k += 1
        socs.append(base_soc - (used - base_kwh + extra) / pack)
    arrivals.append(socs[-1])
    return socs, arrivals


def percentile(sorted_values: list[float], q: float) -> float:
    return sorted_values[min(len(sorted_values) - 1, int(q * len(sorted_values)))]


@dataclass(frozen=True)
class Energy:
    """Energy used up to each mark: the expected case, many varied cases, and a bad day."""

    expected: list[float]
    draws: list[list[float]]
    pessimistic: list[float]


def energy_for(intervals: list[Interval], seed: int = 7) -> Energy:
    rng = random.Random(seed)
    draws = [cumulative_kwh(intervals, Unknowns.draw(rng)) for _ in range(DRAWS)]
    return Energy(
        cumulative_kwh(intervals, Unknowns()),
        draws,
        [percentile(sorted(column), 0.9) for column in zip(*draws, strict=True)],
    )


def plan_from_intervals(
    points: list[tuple[float, float]],
    marks: list[float],
    intervals: list[Interval],
    stations: list[Station],
    start_soc: float,
    reserve: float,
    energy: Energy | None = None,
    stop_cost_min: float = 0.0,
) -> dict[str, Any]:
    energy = energy or energy_for(intervals)
    expected, draws, pessimistic = energy.expected, energy.draws, energy.pessimistic
    candidates = find_candidates(points, marks, stations)
    stops = choose_stops(marks, pessimistic, candidates, start_soc, reserve, stop_cost_min)
    feasible = stops is not None
    plan = stops or []

    soc, arrivals = simulate_plan(marks, expected, plan, start_soc)
    runs = [simulate_plan(marks, d, plan, start_soc) for d in draws]
    columns = [sorted(c) for c in zip(*(r[0] for r in runs), strict=True)]
    drive_min = sum(leg.distance_m / leg.speed for leg in intervals) / 60
    charge_min = sum(s.minutes + STOP_OVERHEAD_MIN for s in plan)
    bought = sum(max(0.0, s.depart_soc - a) for s, a in zip(plan, arrivals, strict=False))
    bought *= R1T_LIKE.usable_kwh
    miles = marks[-1] / physics.M_PER_MI
    flat = [Interval(i.distance_m, i.speed, 0.0, 20.0, 0.0, 0.0) for i in intervals]
    mild = [
        Interval(i.distance_m, i.speed, i.grade, 20.0, i.elevation_m, i.headwind) for i in intervals
    ]
    calm = [
        Interval(i.distance_m, i.speed, i.grade, i.temp_c, i.elevation_m, 0.0) for i in intervals
    ]
    level = [
        Interval(i.distance_m, i.speed, 0.0, i.temp_c, i.elevation_m, i.headwind) for i in intervals
    ]
    used = expected[-1]
    return {
        "feasible": feasible,
        "miles": round(miles, 1),
        "drive_minutes": round(drive_min),
        "charge_minutes": round(charge_min),
        "kwh": round(used, 1),
        "charged_kwh": round(bought, 1),
        "charge_cost_usd": round(bought * PRICE_PER_KWH, 2),
        "wh_per_mi": round(used * 1000 / miles),
        "arrive_soc": round(arrivals[-1], 3),
        "arrive_soc_low": round(columns[-1][int(0.1 * DRAWS)], 3),
        "arrive_soc_high": round(columns[-1][int(0.9 * DRAWS)], 3),
        # Share of simulated trips that never drop below the reserve
        "confidence": round(sum(min(r[1]) >= reserve - 0.005 for r in runs) / DRAWS, 3),
        "energy_drivers_kwh": {
            "flat_mild_calm": round(cumulative_kwh(flat, Unknowns())[-1], 1),
            "hills": round(used - cumulative_kwh(level, Unknowns())[-1], 1),
            "temperature": round(used - cumulative_kwh(mild, Unknowns())[-1], 1),
            "wind": round(used - cumulative_kwh(calm, Unknowns())[-1], 1),
        },
        "stops": [
            {
                "name": s.candidate.station.name,
                "network": s.candidate.station.network,
                "city": s.candidate.station.city,
                "lat": s.candidate.station.lat,
                "lon": s.candidate.station.lon,
                "kw": s.candidate.station.kw,
                "ports": s.candidate.station.ports,
                "mile": round(s.candidate.at_m / physics.M_PER_MI, 1),
                "arrive_soc": round(arrivals[k], 3),
                "depart_soc": round(max(s.depart_soc, arrivals[k]), 3),
                "minutes": round(s.minutes + STOP_OVERHEAD_MIN),
            }
            for k, s in enumerate(plan)
        ],
        "chargers_near_route": len(candidates),
        "profile": [
            {
                "mile": round(m / physics.M_PER_MI, 1),
                "lat": round(p[0], 5),
                "lon": round(p[1], 5),
                "soc": round(s, 3),
                "low": round(c[int(0.1 * DRAWS)], 3),
                "high": round(c[int(0.9 * DRAWS)], 3),
            }
            for m, p, s, c in zip(marks, points, soc, columns, strict=True)
        ],
    }


def slower(intervals: list[Interval], pace: float) -> list[Interval]:
    return [replace(i, speed=i.speed * pace) for i in intervals]


@dataclass(frozen=True)
class Leg:
    """One road route with its terrain and forecast."""

    points: list[tuple[float, float]]
    marks: list[float]
    intervals: list[Interval]
    climb_m: float
    temps_c: list[float]
    heights: list[float] = field(default_factory=list)
    signal: dict[str, Any] | None = None  # connectivity along the way


async def _survey(providers: Providers, route: Route, depart_h: float) -> Leg:
    points, marks, speeds = resample(route)
    n = min(10, max(2, int(marks[-1] / 60_000) + 1))
    at = [round(k * (len(points) - 1) / (n - 1)) for k in range(n)]
    clock = [
        0.0,
        *accumulate((b - a) / v / 3600 for (a, b), v in zip(pairwise(marks), speeds, strict=True)),
    ]
    elevations, weather = await asyncio.gather(
        providers.elevations(points),
        providers.weather([points[i] for i in at], [depart_h + clock[i] for i in at]),
    )
    heights = smooth(elevations)
    return Leg(
        points,
        marks,
        build_intervals(points, marks, speeds, elevations, weather),
        sum(max(0.0, b - a) for a, b in pairwise(heights)),
        [w.temp_c for w in weather],
        heights,
    )


def compare_options(legs: list[Leg], start_soc: float, reserve: float) -> list[dict[str, Any]]:
    """The same trip planned for different priorities. The fastest comes first."""
    _, stations = load_stations()
    fastest = legs[0]
    energy = energy_for(fastest.intervals)
    # Lowest energy: the best road at a gentler pace, since drag grows with speed squared.
    eased = [replace(leg, intervals=slower(leg.intervals, EFFICIENT_PACE)) for leg in legs]
    thrifty = min(eased, key=lambda leg: cumulative_kwh(leg.intervals, Unknowns())[-1])
    cautious = max(0.2, reserve + 0.1)

    def option(
        id_: str,
        name: str,
        note: str,
        why: str,
        leg: Leg,
        e: Energy,
        keep: float,
        stop_cost: float = 0.0,
    ) -> dict[str, Any]:
        plan = plan_from_intervals(
            leg.points, leg.marks, leg.intervals, stations, start_soc, keep, e, stop_cost
        )
        return {
            "id": id_,
            "name": name,
            "note": note,
            "why": why,
            "connectivity": leg.signal,
            "reserve_soc": keep,
            "coldest_f": round(physics_f(min(leg.temps_c))),
            "warmest_f": round(physics_f(max(leg.temps_c))),
            "climb_ft": round(leg.climb_m * 3.281),
            **plan,
        }

    several = f"Compared {len(legs)} roads." if len(legs) > 1 else "The router knows one road."
    out = [
        option(
            "fastest",
            "Fastest",
            "Least total time",
            f"{several} This one takes the least time, and its stops keep driving plus charging "
            "as short as possible.",
            fastest,
            energy,
            reserve,
        ),
        option(
            "efficient",
            "Lowest cost",
            "Least energy, 10% slower",
            f"{several} This uses the least energy. The planner assumes one price everywhere, so "
            "least energy is also the lowest cost.",
            thrifty,
            energy_for(thrifty.intervals),
            reserve,
        ),
        option(
            "fewest_stops",
            "Fewest stops",
            "Charges longer to stop less",
            "The fastest road, planned as if every stop cost an extra hour.",
            fastest,
            energy,
            reserve,
            60.0,
        ),
        option(
            "reserve",
            "Most reserve",
            f"Never below {cautious:.0%}",
            "The fastest road with more charge kept in hand, for cold, wind or a closed charger.",
            fastest,
            energy,
            cautious,
        ),
    ]
    if fastest.signal is None:
        return out
    linked = min(
        legs,
        key=lambda leg: ((s := leg.signal or {})["offline_minutes"], s["weak_cellular_minutes"]),
    )
    out.append(
        option(
            "connected",
            "Best connected",
            "Least time out of reach",
            f"{several} This one spends the fewest minutes with neither an estimated cellular "
            "signal nor a satellite overhead.",
            linked,
            energy if linked is fastest else energy_for(linked.intervals),
            reserve,
        )
    )
    return [*out, balanced(out)]


BALANCE = {"time": 0.4, "energy": 0.2, "connection": 0.2, "margin": 0.2}


def balanced(options: list[dict[str, Any]]) -> dict[str, Any]:
    """The option with the lowest weighted cost, each part scaled from best (0) to worst (1)."""
    possible = [o for o in options if o["feasible"]] or options

    def scaled(values: list[float]) -> list[float]:
        low, high = min(values), max(values)
        return [(v - low) / (high - low) if high > low else 0.0 for v in values]

    parts = {
        "time": scaled([o["drive_minutes"] + o["charge_minutes"] for o in possible]),
        "energy": scaled([o["kwh"] for o in possible]),
        "connection": scaled([o["connectivity"]["offline_minutes"] for o in possible]),
        "margin": scaled([-o["arrive_soc_low"] for o in possible]),
    }
    cost = [sum(BALANCE[k] * v[i] for k, v in parts.items()) for i in range(len(possible))]
    best = possible[cost.index(min(cost))]
    return {
        **best,
        "id": "balanced",
        "name": "Balanced",
        "note": f"Same as {best['name'].lower()}",
        "why": "Weighs time 40%, energy 20%, connection 20% and spare charge 20%. Of the options "
        f"above, “{best['name']}” scores best.",
    }


async def plan_trip(
    providers: Providers,
    origin: Place,
    destination: Place,
    start_soc: float,
    reserve: float,
    depart_h: float = 0.0,
    constellation: Constellation | None = None,
) -> dict[str, Any]:
    routes = await providers.routes(origin, destination)
    if sum(routes[0].distances_m) < 1_000:
        raise NotFoundError("Those places are less than a mile apart.")
    if sum(routes[0].distances_m) > 3_000_000:
        raise NotFoundError("That trip is over 1,860 miles. Try a shorter leg.")
    road = resample(routes[0])[0]
    (alerts_from, alerts), (closures_from, closed), *legs = await asyncio.gather(
        conditions.or_unavailable(conditions.weather_alerts(providers, road)),
        conditions.or_unavailable(conditions.closures(providers, road)),
        *(_survey(providers, r, depart_h) for r in routes[:2]),
    )
    if constellation:
        legs = await asyncio.to_thread(_with_signal, legs, constellation, depart_h)
    options = await asyncio.to_thread(compare_options, list(legs), start_soc, reserve)
    updated, _ = load_stations()
    return {
        "origin": origin.label,
        "destination": destination.label,
        "start_soc": start_soc,
        "depart_in_hours": depart_h,
        "charger_data_updated": updated,
        "price_per_kwh": PRICE_PER_KWH,
        "routes_compared": len(legs),
        "conditions": {
            "alerts": alerts,
            "alerts_source": alerts_from,
            "closures": closed,
            "closures_source": closures_from,
            "satellites": constellation.freshness(time.time()) if constellation else None,
        },
        **options[0],
        "options": options,
    }


def _with_signal(legs: list[Leg], group: Constellation, depart_h: float) -> list[Leg]:
    _, stations = load_stations()
    sites = [(s.lat, s.lon) for s in stations]
    leave = time.time() + depart_h * 3600
    out = []
    for leg in legs:
        hours = [0.0, *accumulate(i.distance_m / i.speed / 3600 for i in leg.intervals)]
        out.append(
            replace(
                leg,
                signal=conditions.connectivity(leg.points, hours, leg.heights, sites, group, leave),
            )
        )
    return out


def physics_f(c: float) -> float:
    return c * 9 / 5 + 32
