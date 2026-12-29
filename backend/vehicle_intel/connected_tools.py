"""The copilot's tools for satellites, connections and the fleet.

Like its other tools, these only calculate. Each result says where its numbers come from and when,
so the answer can say so too.
"""

import asyncio
import time
from dataclasses import dataclass, field, replace
from datetime import UTC, datetime
from typing import Any

from .drive import Drive, Tracker, run_drive
from .features import FeatureTracker
from .insights import MAIN_HORIZON, SYSTEMS, load_models
from .live import LIVE_SECONDS, START_AT, TRUCKS, InjectionIn, injection_for
from .mission import (
    FLEET_EVENTS,
    WARMUP_S,
    Mission,
    build_world,
    fleet_network,
    mission_epoch,
    play,
    policies,
    run_network,
)
from .network import NetworkFault, Policy
from .providers import Providers
from .satellites import (
    DEFAULT_MIN_ELEVATION,
    ConstellationSource,
    outlook,
    saved_constellation,
)
from .simulator import SCENARIOS, Injection, simulate
from .telemetry import ChartError, correlation

SIMULATED = "Simulated radio links. Satellite positions are calculated from real orbits."
VISIBILITY = (
    "Calculated from public orbital data. It shows where satellites are, not whether Amazon Leo "
    "service is available there."
)
CHARTABLE = {
    "latency": ("Latency", "ms"),
    "packet_loss": ("Packet loss", "%"),
    "signal": ("Signal strength", "%"),
    "stored_messages": ("Messages waiting", ""),
    "speed": ("Speed", "mph"),
    "satellites_in_view": ("Satellites in view", ""),
    "cellular_loss_risk": ("Chance of losing cellular", "%"),
}


def _tool(
    name: str, description: str, properties: dict[str, Any], required: list[str]
) -> dict[str, Any]:
    return {
        "type": "function",
        "function": {
            "name": name,
            "description": description,
            "parameters": {"type": "object", "properties": properties, "required": required},
        },
    }


TOOLS = [
    _tool(
        "get_satellites",
        "Amazon Leo satellites above a US place now, and when the next gap comes. Leave out the "
        "place to use the vehicle's position.",
        {"place": {"type": "string", "description": "City, State"}},
        [],
    ),
    _tool(
        "get_connection",
        "How the vehicle is connected: link in use, quality, why it last switched, stored and "
        "recovered messages, outages, and the forecast for losing cellular.",
        {},
        [],
    ),
    _tool(
        "what_if_link_fails",
        "Replays this drive with one kind of link failing from now for 2 minutes, and compares.",
        {"link": {"type": "string", "enum": ["satellite", "cellular"]}},
        ["link"],
    ),
    _tool(
        "compare_fleet_connections",
        "Connection quality of all 12 trucks, worst first, on a normal day or during an event.",
        {"event": {"type": "string", "enum": list(FLEET_EVENTS)}},
        [],
    ),
    _tool(
        "rank_fleet_health",
        "Which of the 12 live trucks has a fault or is most likely to raise an alarm next.",
        {},
        [],
    ),
    _tool(
        "chart_connection",
        "Draw a chart of connection readings. line: one or more over time. scatter: the second "
        "against the first.",
        {
            "kind": {"type": "string", "enum": ["line", "scatter"]},
            "readings": {"type": "array", "items": {"type": "string", "enum": list(CHARTABLE)}},
        },
        ["kind", "readings"],
    ),
]
NAMES = {t["function"]["name"] for t in TOOLS}


@dataclass(frozen=True)
class Connection:
    """Which simulated mission the question is about, and the moment in it."""

    mission: Mission
    seed: int
    t: int
    policy: Policy = field(default_factory=Policy)
    # False when it only serves as an example, because no mission is open.
    on_screen: bool = True

    def drive(self) -> Drive:
        fault = self.mission.vehicle_fault
        injection = Injection(fault.fault, WARMUP_S + fault.at) if fault else None
        total = WARMUP_S + self.mission.seconds
        return run_drive(self.mission.drive, self.seed, total, injection)


def _ago(seconds: int) -> str:
    return f"{seconds} seconds ago" if seconds < 90 else f"{round(seconds / 60, 1)} minutes ago"


def _cellular_only_offline(c: Connection, t: int) -> int:
    world = build_world(c.mission, c.seed)
    ticks = run_network(world, policies(c.policy)["cellular"][1]).ticks
    return sum(not x.connected for x in ticks[1 : t + 1])


def connection_status(c: Connection) -> dict[str, Any]:
    p = play(c.mission, c.seed, c.policy)
    s, t = p["series"], min(c.t, p["seconds"] - 1)
    past = [e for e in p["events"] if e["t"] <= t]

    def of(kind: str) -> list[dict[str, str]]:
        return [
            {"what": e["title"], "why": e["detail"], "when": _ago(t - e["t"])}
            for e in past
            if e["kind"] == kind
        ]

    active = s["active"][t]
    link = list(p["links"].values())[active] if active >= 0 else None
    risk = s["risk"][t]
    outages = [e for e in past if e["kind"] == "outage"]
    return {
        "mission": p["name"],
        "seconds_into_mission": t,
        "link_in_use": link["name"] if link else "none, telemetry is being stored",
        "latency_ms": link["latency_ms"][t] if link else None,
        "packet_loss_percent": link["loss_pct"][t] if link else None,
        "reaching_the_cloud": bool(s["connected"][t]),
        "messages_waiting": s["waiting"][t],
        "messages_delivered": s["delivered"][t],
        "chance_of_losing_cellular_in_60_s_percent": "cellular is already gone"
        if risk is None
        else round(risk * 100),
        "satellites_in_view": s["satellites"][t],
        "serving_satellite": s["serving"][t] or "none",
        "seconds_until_that_satellite_sets": s["seconds_left"][t],
        "switches_between_kinds_of_link": of("failover")[-3:] or "none yet",
        "outages": of("outage")[-2:] or "none yet",
        "reconnections": of("recovery")[-2:],
        # Kept to a count: a model asked why the truck switched links once explained one of these.
        "moves_from_satellite_to_satellite_on_the_same_link": len(of("handoff")),
        "seconds_offline_so_far": t - sum(s["connected"][1 : t + 1]),
        "seconds_offline_so_far_if_it_had_only_cellular": _cellular_only_offline(c, t),
        "outages_so_far": len(outages),
        "recovered": [
            {"what": e["title"], "detail": e["detail"], "when": _ago(t - e["t"])}
            for e in past
            if e["kind"] == "sync"
        ],
        "source": SIMULATED,
    }


def what_if(c: Connection, link: str) -> dict[str, Any]:
    kind: Any = {"satellite": "satellite_loss", "cellular": "cellular_outage"}[link]
    at = min(c.t, c.mission.seconds - 130)
    changed = replace(
        c.mission, network_faults=(*c.mission.network_faults, NetworkFault(kind, at, 120))
    )
    before, after = play(c.mission, c.seed, c.policy), play(changed, c.seed, c.policy)

    def brief(p: dict[str, Any]) -> dict[str, Any]:
        r = p["result"]
        return {
            "seconds_offline": r["offline_s"],
            "outages": r["outages"],
            "most_messages_waiting": r["peak_waiting"],
            "messages_lost": r["dropped"],
            "longest_wait_for_an_alert_s": r["critical_longest_wait_s"],
        }

    return {
        "tested": f"The {link} link fails for 120 seconds from second {at}",
        "as_planned": brief(before),
        "with_the_failure": brief(after),
        "source": SIMULATED,
    }


def fleet_connections(event: str) -> dict[str, Any]:
    f = fleet_network(event)
    rows = sorted(f["trucks"], key=lambda t: -t["result"]["offline_s"])
    return {
        "situation": f["title"],
        "minutes_covered": round(f["seconds"] / 60),
        "worst_first": [
            {
                "truck": t["name"],
                "where": t["place"],
                "seconds_offline": t["result"]["offline_s"],
                "outages": t["result"]["outages"],
                "messages_delivered_percent": round(t["result"]["delivered_share"] * 100),
            }
            for t in rows[:5]
        ],
        "fleet_messages_sent": sum(t["result"]["created"] for t in rows),
        "fleet_messages_delivered": sum(t["result"]["delivered"] for t in rows),
        "fleet_messages_lost": sum(t["result"]["dropped"] for t in rows),
        "source": SIMULATED,
    }


def rank_health(t: int, injections: list[InjectionIn]) -> dict[str, Any]:
    t = min(max(t, START_AT), LIVE_SECONDS - 1)
    models = load_models()[0]
    rows = []
    for i, truck in enumerate(TRUCKS):
        tracker, features, alerts = Tracker(), FeatureTracker(), []
        readings = simulate(
            SCENARIOS[truck.scenario], truck.seed, LIVE_SECONDS,
            injection=injection_for(i, injections),
        )  # fmt: skip
        for r in readings:
            alerts += [e for e in tracker.update(r) if e.severity != "info"]
            features.update(r, tracker)
            if r.t >= t:
                break
        x = features.vector()
        confirmed = {e.fault for e in alerts}
        risks = {
            s.name: models[s.id][MAIN_HORIZON].probability(x)
            for s in SYSTEMS.values()
            if s.fault not in confirmed
        }
        system = max(risks, key=lambda k: risks[k])
        rows.append((bool(alerts), risks[system], truck.name, system, [e.title for e in alerts]))
    rows.sort(key=lambda r: (-r[0], -r[1]))
    return {
        "minutes_into_session": round(t / 60, 1),
        "confirmed_faults": [{"truck": r[2], "alerts": r[4]} for r in rows if r[0]] or "none",
        "most_likely_next_alarm": [
            {"truck": r[2], "system": r[3], "chance_in_next_60_s_percent": round(r[1] * 100)}
            for r in sorted(rows, key=lambda r: -r[1])[:3]
        ],
        "note": "Forecasts look 60 seconds ahead only. A low chance is not a promise.",
        "source": "Simulated fleet, checked by the same detectors and models as the Live page.",
    }


def chart(c: Connection, kind: str, readings: list[str]) -> dict[str, Any]:
    names = [r for r in dict.fromkeys(readings) if r in CHARTABLE][:4]
    if kind not in ("line", "scatter") or len(names) < (2 if kind == "scatter" else 1):
        raise ChartError("Choose at least two readings for a scatter chart, or one for a line.")
    if c.t < 20:
        raise ChartError("There is not enough data yet. Let the mission play a little longer.")
    p = play(c.mission, c.seed, c.policy)
    s, links = p["series"], list(p["links"].values())
    # A link that is down has no latency, so only moments when every reading exists are drawn.
    times = [t for t in range(0, min(c.t, p["seconds"] - 1) + 1, 2) if s["active"][t] >= 0]

    def value(name: str, t: int) -> float | None:
        link = links[s["active"][t]]
        got = {
            "latency": link["latency_ms"][t],
            "packet_loss": link["loss_pct"][t],
            "signal": link["signal"][t] * 100,
            "stored_messages": s["waiting"][t],
            "speed": s["speed_mph"][t],
            "satellites_in_view": s["satellites"][t],
            "cellular_loss_risk": None if s["risk"][t] is None else s["risk"][t] * 100,
        }[name]
        return None if got is None else round(float(got), 1)

    rows = [(t, [value(n, t) for n in names]) for t in times]
    rows = [r for r in rows if None not in r[1]]
    if len(rows) < 10:
        raise ChartError("There are too few moments with all of those readings.")
    columns = [[float(r[1][i] or 0.0) for r in rows] for i in range(len(names))]
    labels = [CHARTABLE[n][0] for n in names]
    out: dict[str, Any] = {
        "kind": kind,
        "signals": {n: {"label": CHARTABLE[n][0], "unit": CHARTABLE[n][1]} for n in names},
        "from_s": rows[0][0],
        "to_s": rows[-1][0],
    }
    if kind == "scatter":
        return out | {
            "title": f"{labels[1]} against {labels[0].lower()}",
            "points": [list(x) for x in zip(columns[0], columns[1], strict=True)],
            "correlation": correlation(columns[0], columns[1]),
        }
    return out | {
        "title": ", ".join(labels),
        "x": [r[0] for r in rows],
        "series": dict(zip(names, columns, strict=True)),
        "events": [
            {"t": e["t"], "title": e["title"], "severity": e["severity"]}
            for e in p["events"]
            if e["kind"] in ("failover", "outage") and rows[0][0] <= e["t"] <= rows[-1][0]
        ],
    }


async def satellites(
    place: str | None, c: Connection, source: ConstellationSource, providers: Providers
) -> dict[str, Any]:
    if place:
        found = await providers.geocode(place[:80], 1)
        if not found:
            return {"error": "Could not find that US place."}
        lat, lon, label = found[0].lat, found[0].lon, found[0].label
    else:
        lat, lon = c.mission.path[0]
        label = c.mission.place
    # A mission has its own date, so its sky is the one the globe shows, not tonight's.
    if c.on_screen and not place:
        group, now = saved_constellation(), mission_epoch(c.mission, c.seed) + c.t
        path = play(c.mission, c.seed, c.policy)["series"]
        lat, lon = path["lat"][c.t], path["lon"][c.t]
    else:
        group, now = await source.get(), time.time()
    o = await asyncio.to_thread(outlook, group, lat, lon, now, 6, DEFAULT_MIN_ELEVATION)
    gap = o["next_gap"]
    until = datetime.fromisoformat(gap["start"]).timestamp() - now if gap else 0
    # Which satellite that is up now stays up longest, and for how much longer.
    last = max((p for p in o["passes"] if p["starts_before"]), key=lambda p: p["set"], default=None)
    return {
        "place": label,
        "time_utc": datetime.fromtimestamp(now, UTC).strftime("%H:%M"),
        "moment": "this point of the simulated drive"
        if c.on_screen and not place
        else "right now, for real",
        "angle_limit_degrees": DEFAULT_MIN_ELEVATION,
        "in_view_now": [
            {"name": s["name"], "elevation_degrees": s["elevation"], "distance_km": s["range_km"]}
            for s in o["in_view"][:6]
        ],
        "count_in_view": len(o["in_view"]),
        "last_of_these_sets": None
        if last is None
        else {
            "name": last["name"],
            "in_minutes": round((datetime.fromisoformat(last["set"]).timestamp() - now) / 60, 1),
        },
        "next_time_with_none_in_view": "none in the next 6 hours"
        if gap is None
        else {"in_minutes": round(max(0, until) / 60, 1), "lasting_seconds": gap["seconds"]},
        "orbital_data": f"{o['freshness']['source']}, typically "
        f"{round(o['freshness']['median_age_hours'])} hours old",
        "source": VISIBILITY,
    }


async def run(
    name: str,
    args: dict[str, Any],
    c: Connection,
    source: ConstellationSource,
    providers: Providers,
    fleet: tuple[int, list[InjectionIn]],
) -> Any:
    if name == "get_satellites":
        return await satellites(str(args.get("place") or "") or None, c, source, providers)
    if name == "get_connection":
        return await asyncio.to_thread(connection_status, c)
    if name == "what_if_link_fails":
        return await asyncio.to_thread(what_if, c, str(args["link"]))
    if name == "compare_fleet_connections":
        event = str(args.get("event") or "none")
        return await asyncio.to_thread(
            fleet_connections, event if event in FLEET_EVENTS else "none"
        )
    if name == "rank_fleet_health":
        return await asyncio.to_thread(rank_health, *fleet)
    if name == "chart_connection":
        return await asyncio.to_thread(chart, c, str(args["kind"]), list(args["readings"]))
    return {"error": "Unknown tool."}
