"""Connected-vehicle missions: one simulated drive with radio links, faults and telemetry delivery.

A mission is a pure function of its specification and seed. Only the *causes* are scripted: the
coverage along the road, and the faults. Everything reported as an event (a detection, a warning,
a failover, a recovery) is found by running the same detectors, models, connection manager and
delivery protocol as the rest of the project, so changing a cause changes the outcome.

Satellite positions are calculated from the saved orbital elements at a fixed date.
"""

import heapq
import json
import math
import random
from dataclasses import asdict, dataclass, field, replace
from datetime import UTC, datetime
from functools import lru_cache
from itertools import pairwise
from typing import Any

from .delivery import Backoff, Inbox, Outbox, Priority, Shadow
from .detectors import Event, c_to_f
from .drive import run_drive
from .insights import SYSTEMS, insights
from .network import (
    FAULT_NAMES,
    LINKS,
    ConnectionManager,
    Decision,
    LinkId,
    NetworkFault,
    Policy,
    Sample,
    SignalHistory,
    Sky,
    Zone,
    cellular_signals,
    fault_factor,
    link_samples,
    registered,
    track_sky,
)
from .outage import cellular_risk
from .physics import M_PER_MI, MPS_PER_MPH
from .satellites import DEFAULT_MIN_ELEVATION, Observer, passes, snapshot
from .simulator import Fault, Injection
from .trip import DATA, haversine_m, load_stations

WARMUP_S = 240  # the detectors learn the truck before the mission starts
EPOCH = datetime(2026, 12, 28, 18, tzinfo=UTC).timestamp()
SEND_PER_S = 40  # messages the vehicle will send in one second while catching up
LINK_IDS: tuple[LinkId, ...] = ("5g", "lte", "wifi", "satellite")


@dataclass(frozen=True)
class VehicleFault:
    fault: Fault
    at: int


@dataclass(frozen=True)
class Mission:
    id: str
    name: str
    summary: str
    place: str
    path: tuple[tuple[float, float], ...]
    zones: tuple[Zone, ...]
    network_faults: tuple[NetworkFault, ...] = ()
    vehicle_fault: VehicleFault | None = None
    drive: str = "normal"
    rain: float = 0.0
    seconds: int = 600
    seed: int = 1
    min_elevation: float = DEFAULT_MIN_ELEVATION
    charger_down_at: int | None = None
    speedup: int = 10
    epoch_offset_s: int = 0


TOWN = Zone(120, 0.85, 0.9)
RURAL = Zone(120, 0.1, 0.62)

MISSIONS: dict[str, Mission] = {
    m.id: m
    for m in (
        Mission(
            "demo",
            "Engineering demo",
            "Cellular fades, the truck moves to a satellite, the motor starts to overheat, and "
            "then every link drops at the worst moment.",
            "Angeles Crest Highway, California",
            ((34.206, -118.200), (34.258, -118.105), (34.345, -118.000), (34.352, -117.930)),
            (
                Zone(70, 0.85, 0.9), Zone(45, 0.25, 0.5), Zone(50, 0.05, 0.27),
                Zone(295, 0.0, 0.02, 10),
                Zone(140, 0.2, 0.8),
            ),
            (NetworkFault("satellite_loss", 340, 90),),
            VehicleFault(Fault.COOLING, 165),
            seed=74,
        ),
        Mission(
            "yosemite",
            "Los Angeles to Yosemite: the last 20 miles",
            "The climb into the park from Oakhurst. Coverage comes and goes, and the valley walls "
            "hide much of the sky.",
            "Wawona Road (CA-41), California",
            (
                (37.328, -119.649), (37.479, -119.639), (37.537, -119.656), (37.651, -119.702),
                (37.716, -119.677),
            ),
            (
                Zone(100, 0.7, 0.85), Zone(140, 0.05, 0.45, 15), Zone(200, 0.0, 0.05, 38),
                Zone(90, 0.0, 0.5, 20), Zone(200, 0.0, 0.03, 50), Zone(170, 0.3, 0.75, 25),
            ),
            drive="mountain_climb",
            seconds=900,
        ),
        Mission(
            "mountain",
            "Cellular outage on a mountain road",
            "A long stretch with no cellular signal and nothing else wrong.",
            "Angeles Crest Highway, California",
            ((34.258, -118.105), (34.345, -118.000), (34.352, -117.930)),
            (Zone(120, 0.6, 0.8), Zone(300, 0.0, 0.0, 12), Zone(180, 0.4, 0.8)),
            drive="mountain_climb",
        ),
        Mission(
            "handoff",
            "Satellite handoff while the motor overheats",
            "Open desert with no cellular. The truck has to change satellites while it reports a "
            "cooling failure.",
            "Interstate 15 near Baker, California",
            ((35.265, -116.074), (35.470, -115.780), (35.613, -115.389)),
            (Zone(60, 0.3, 0.7), Zone(480, 0.0, 0.0, 2), Zone(120, 0.5, 0.8)),
            vehicle_fault=VehicleFault(Fault.COOLING, 180),
            drive="highway",
        ),
        Mission(
            "broker",
            "Fleet-wide network interruption",
            "Every radio link is fine, but the message broker goes away and then the backend "
            "stops answering.",
            "Interstate 5, Los Angeles",
            ((34.05, -118.24), (34.15, -118.36), (34.33, -118.50)),
            (TOWN, TOWN, TOWN, TOWN, TOWN),
            (NetworkFault("broker_disconnect", 150, 110), NetworkFault("backend_down", 380, 45)),
        ),
        Mission(
            "recovery",
            "Emergency telemetry recovery",
            "A tire starts to leak inside a tunnel-like dead zone with no cellular and no sky. "
            "The alert has to wait, then arrive first.",
            "Sierra canyon road, California",
            ((36.80, -118.60), (36.79, -118.72), (36.76, -118.85)),
            (Zone(110, 0.3, 0.7, 10), Zone(260, 0.0, 0.0, 85), Zone(230, 0.4, 0.8, 10)),
            vehicle_fault=VehicleFault(Fault.TIRE, 130),
        ),
        Mission(
            "weather",
            "Severe weather and a closed charger",
            "Snow weakens the satellite signal and slows the cellular network, and the next "
            "charger goes offline.",
            "Interstate 80 near Donner Pass, California",
            ((39.170, -120.780), (39.310, -120.530), (39.328, -120.293), (39.328, -120.183)),
            (
                Zone(150, 0.3, 0.7, 10), Zone(120, 0.0, 0.4, 20), Zone(140, 0.0, 0.1, 20),
                Zone(190, 0.2, 0.7, 10),
            ),
            (NetworkFault("high_latency", 120, 100), NetworkFault("packet_loss", 330, 80)),
            drive="winter_drive",
            rain=0.8,
            charger_down_at=290,
        ),
    )
}  # fmt: skip


@dataclass(frozen=True)
class TimelineEvent:
    t: int
    kind: str  # fault | detection | prediction | failover | handoff | outage | recovery | sync
    severity: str  # info | warning | critical | good
    title: str
    detail: str
    source: str  # scripted | physics | model | orbit | simulated


@dataclass
class Delivery:
    """What happened to the messages in one run."""

    created: int = 0
    accepted: int = 0
    duplicates: int = 0
    out_of_order: int = 0
    dropped: int = 0
    resent: int = 0
    pending: int = 0
    peak_waiting: int = 0
    critical_created: int = 0
    critical_accepted: int = 0
    critical_wait_s: list[float] = field(default_factory=list)
    latencies: list[float] = field(default_factory=list)  # seconds, creation to acceptance


@dataclass(frozen=True)
class Tick:
    link: LinkId | None
    connected: bool
    waiting: int
    accepted: int
    watts: float


@dataclass(frozen=True)
class Run:
    ticks: list[Tick]
    decisions: list[tuple[int, Decision]]
    delivery: Delivery
    shadow: Shadow
    outages: list[tuple[int, int, int | None]]  # from, until, when caught up again
    recovered_critical: list[tuple[int, str]]


@dataclass(frozen=True)
class World:
    """Everything that does not depend on how the connection is managed."""

    mission: Mission
    seed: int
    path: list[tuple[float, float]]
    speeds: list[float]
    charge: list[float]
    range_mi: list[float]
    motor_f: list[float]
    motor_expected_f: list[float]
    events: list[Event]
    warnings: list[tuple[int, str, float]]  # when a model first warned, system, probability
    sky: list[Sky]
    samples: list[dict[LinkId, Sample]]
    risk: list[float | None]


def walk(path: tuple[tuple[float, float], ...], metres: list[float]) -> list[tuple[float, float]]:
    """Positions after driving each distance along the path. Stops at the end."""
    legs = [(a, b, haversine_m(a, b)) for a, b in pairwise(path)]
    out = []
    for d in metres:
        for a, b, length in legs:
            if d <= length:
                f = d / length
                out.append((a[0] + (b[0] - a[0]) * f, a[1] + (b[1] - a[1]) * f))
                break
            d -= length
        else:
            out.append(path[-1])
    return out


def mission_epoch(mission: Mission, seed: int) -> float:
    """When a mission takes place. Fixed, so that a replay always has the same sky."""
    return EPOCH + mission.epoch_offset_s + (seed % 97) * 60


def build_world(mission: Mission, seed: int) -> World:
    total = WARMUP_S + mission.seconds
    fault = mission.vehicle_fault
    injection = Injection(fault.fault, WARMUP_S + fault.at) if fault else None
    drive = run_drive(mission.drive, seed, total, injection)
    readings = drive.readings[WARMUP_S:]
    travelled, metres = 0.0, []
    for r in readings:
        travelled += r.speed_mps
        metres.append(travelled)
    path = walk(mission.path, metres)

    rng = random.Random(f"network:{mission.id}:{seed}")
    n = mission.seconds
    zones = list(mission.zones)
    nr, lte = cellular_signals(zones, n, rng)
    horizon = []
    wifi = []
    for z in zones:
        horizon += [z.horizon] * z.seconds
        wifi += [z.wifi] * z.seconds
    horizon += [zones[-1].horizon] * max(0, n - len(horizon))
    wifi += [zones[-1].wifi] * max(0, n - len(wifi))

    start = mission_epoch(mission, seed)
    usable = [s for s in snapshot() if s.at_operating_altitude]
    # The truck covers a few miles, so passes over the middle of the path are the candidates.
    middle = Observer(*path[n // 2])
    found = passes(usable, middle, start, start + n, mission.min_elevation - 1)
    sky = track_sky(found, path, start, mission.min_elevation, horizon, rng)

    faults = list(mission.network_faults)
    history, samples, risk = SignalHistory(), [], []
    outages = [f for f in faults if f.kind == "cellular_outage"]
    fade = [min((fault_factor(f, t) for f in outages), default=1.0) for t in range(n)]
    nr, lte = (registered([s * k for s, k in zip(x, fade, strict=True)]) for x in (nr, lte))
    for t in range(n):
        s = link_samples(t, nr[t], lte[t], wifi[t], sky[t], mission.rain, faults, rng)
        samples.append(s)
        x = history.update(s)
        risk.append(None if x is None else cellular_risk(x))

    found_out = insights(drive)
    warnings = []
    for system in SYSTEMS.values():
        got = found_out["systems"][system.id]
        for t, p in zip(found_out["t"], got["risk"]["60"], strict=True):
            if t >= WARMUP_S and p is not None and p >= got["threshold"]:
                warnings.append((t - WARMUP_S, system.id, p))
                break
    return World(
        mission, seed, path,
        [r.speed_mps / MPS_PER_MPH for r in readings],
        [r.soc for r in readings],
        drive.range_mi[WARMUP_S:],
        [c_to_f(r.motor_temp_c) for r in readings],
        [c_to_f(x) for x in drive.expected_motor_c[WARMUP_S:]],
        [replace(e, t=e.t - WARMUP_S) for e in drive.events if e.t >= WARMUP_S],
        warnings, sky, samples, risk,
    )  # fmt: skip


def run_network(world: World, policy: Policy) -> Run:
    """Sends every message through the simulated network, one second at a time."""
    rng = random.Random(f"delivery:{world.mission.id}:{world.seed}")
    manager = ConnectionManager(policy)
    outbox, inbox, shadow = Outbox("vehicle-1"), Inbox(), Shadow()
    backoff = Backoff(rng)
    faults = world.mission.network_faults
    alerts: dict[int, list[tuple[str, str]]] = {}
    for e in world.events:
        if e.severity != "info":
            alerts.setdefault(e.t, []).append((e.title, e.severity))
    for t, system, p in world.warnings:
        alerts.setdefault(t, []).append((f"{SYSTEMS[system].name} warning, {p:.0%}", "warning"))

    arrivals: list[tuple[float, int, int]] = []  # when, seq, lowest seq held by the sender
    acks: list[tuple[float, int]] = []
    born: dict[int, tuple[float, Priority, str, dict[str, Any]]] = {}
    out = Delivery()
    ticks: list[Tick] = []
    decisions: list[tuple[int, Decision]] = []
    outages: list[tuple[int, int, int | None]] = []
    recovered: list[tuple[int, str]] = []
    connected, retry_at, down_since = False, 0.0, None
    catching_up: int | None = None

    def create(t: int, priority: Priority, kind: str, body: dict[str, Any]) -> None:
        m = outbox.add(t, priority, kind, body)
        born[m.seq] = (t, priority, kind, body)
        out.created += 1
        out.critical_created += priority is Priority.CRITICAL

    for t in range(world.mission.seconds):
        samples = world.samples[t]
        was_active = manager.active
        for d in manager.step(t, samples, world.risk[t]):
            decisions.append((t, d))
        on = {f.kind for f in faults if f.active(t)}

        gps = "gps_loss" not in on
        create(t, Priority.ROUTINE, "telemetry", {"speed": round(world.speeds[t]), "gps": gps})
        if t % 5 == 0:
            reported = {
                "charge": round(world.charge[t] * 100), "link": manager.active or "none", "gps": gps
            }  # fmt: skip
            create(t, Priority.STATE, "shadow", {"state": {"reported": reported}})
        for title, severity in alerts.get(t, []):
            create(t, Priority.CRITICAL, "alert", {"title": title, "severity": severity})

        # The radio link and the session with the broker are separate things that can each fail.
        radio = manager.usable(t) and manager.active is not None and samples[manager.active].up
        if not radio or "broker_disconnect" in on:
            connected = False
            if radio and t >= retry_at:
                retry_at = t + backoff.next()
            elif not radio:
                backoff.reset()
                retry_at = t
        elif not connected and t >= retry_at:
            connected = True
            backoff.reset()
            outbox.reconnected()
        elif connected and manager.active is not was_active:
            outbox.reconnected()

        healthy = connected and "backend_down" not in on
        if not healthy and down_since is None and t > 0:
            down_since = t
        if healthy and down_since is not None:
            if t - down_since >= 2:
                outages.append((down_since, t, None))
                catching_up = len(outages) - 1
            down_since = None

        if connected and manager.active:
            s = samples[manager.active]
            limit = max(2, min(SEND_PER_S, int(s.mbps * 4)))
            for m in outbox.due(t, limit):
                if rng.random() >= s.loss and "backend_down" not in on:
                    way = max(0.004, rng.gauss(s.latency_ms, s.jitter_ms) / 2000)
                    heapq.heappush(arrivals, (t + way, m.seq, outbox.oldest))
        while arrivals and arrivals[0][0] < t + 1:
            at, seq, oldest = heapq.heappop(arrivals)
            when, priority, kind, body = born[seq]
            if inbox.accept(seq, oldest):
                out.latencies.append(at - when)
                if kind == "shadow":
                    shadow.update(body, at)
                if priority is Priority.CRITICAL:
                    out.critical_accepted += 1
                    out.critical_wait_s.append(at - when)
                    if at - when > 2:
                        recovered.append((t, body["title"]))
            # The acknowledgement travels back over the same link and can be lost too.
            if connected and manager.active:
                s = samples[manager.active]
                if rng.random() >= s.loss:
                    heapq.heappush(acks, (at + s.latency_ms / 2000, seq))
        arrived = []
        while acks and acks[0][0] < t + 1:
            arrived.append(heapq.heappop(acks)[1])
        outbox.ack(arrived)
        if catching_up is not None and healthy and len(outbox) <= 4:
            a, b, _ = outages[catching_up]
            outages[catching_up] = (a, b, t)
            catching_up = None
        out.peak_waiting = max(out.peak_waiting, len(outbox))
        ticks.append(Tick(manager.active, healthy, len(outbox), inbox.accepted, manager.watts))

    if down_since is not None and world.mission.seconds - down_since >= 2:
        outages.append((down_since, world.mission.seconds, None))
    out.accepted, out.duplicates = inbox.accepted, inbox.duplicates
    out.out_of_order, out.dropped, out.resent = inbox.out_of_order, outbox.dropped, outbox.resent
    out.pending = len(outbox)
    return Run(ticks, decisions, out, shadow, outages, recovered)


def percentile(values: list[float], q: float) -> float | None:
    if not values:
        return None
    ordered = sorted(values)
    return ordered[min(len(ordered) - 1, math.ceil(q * len(ordered)) - 1)]


def summarise(run: Run) -> dict[str, Any]:
    d, ticks = run.delivery, run.ticks
    ms = [x * 1000 for x in d.latencies]
    offline = sum(not t.connected for t in ticks[1:])
    caught_up = [c - b for _, b, c in run.outages if c is not None]
    switches = [x for _, x in run.decisions if x.kind == "switch" and x.old]
    gaps = [x.gap_s for x in switches if x.gap_s > 0]
    return {
        "created": d.created,
        "delivered": d.accepted,
        "delivered_share": round(d.accepted / max(1, d.created), 4),
        "waiting_at_end": d.pending,
        "dropped": d.dropped,
        "duplicates_ignored": d.duplicates,
        "out_of_order": d.out_of_order,
        "resent": d.resent,
        "peak_waiting": d.peak_waiting,
        "critical_created": d.critical_created,
        "critical_delivered": d.critical_accepted,
        "critical_longest_wait_s": round(max(d.critical_wait_s, default=0.0), 2),
        "latency_ms": {
            k: None if (v := percentile(ms, q)) is None else round(v)
            for k, q in (("p50", 0.5), ("p95", 0.95), ("p99", 0.99))
        },
        "offline_s": offline,
        "outages": len(run.outages),
        "recovery_s": max(caught_up, default=None),
        "switches": len(switches),
        "switches_without_a_gap": len(switches) - len(gaps),
        "average_watts": round(sum(t.watts for t in ticks) / len(ticks), 1),
        "satellite_share": round(sum(t.link == "satellite" for t in ticks) / len(ticks), 3),
    }


# Ways of managing the same drive, from simplest to the one the app uses.
def policies(policy: Policy) -> dict[str, tuple[str, Policy]]:
    never = 9.0
    return {
        "cellular": ("Cellular only", replace(policy, satellite=False, predictive=False)),
        "reactive": ("Switch after the link dies", replace(policy, margin=never, predictive=False)),
        "scored": ("Score every link", replace(policy, predictive=False)),
        "predictive": ("Score and predict", replace(policy, predictive=True)),
    }


def _pretty(link: LinkId | None) -> str:
    return LINKS[link].name if link else "no link"


def timeline(world: World, run: Run) -> list[TimelineEvent]:
    out: list[TimelineEvent] = []
    m = world.mission

    def add(*args: Any) -> None:
        out.append(TimelineEvent(*args))

    for f in m.network_faults:
        add(f.at, "fault", "warning", FAULT_NAMES[f.kind],
            f"Injected for {f.duration} seconds.", "scripted")  # fmt: skip
        if f.at + f.duration < m.seconds:
            add(f.at + f.duration, "recovery", "info", f"{FAULT_NAMES[f.kind]} cleared", "",
                "scripted")  # fmt: skip
    if m.vehicle_fault:
        add(m.vehicle_fault.at, "fault", "warning", FAULT_LABELS[m.vehicle_fault.fault],
            "Injected. The detectors are not told.", "scripted")  # fmt: skip
    warned = {SYSTEMS[system].fault: t for t, system, _ in world.warnings}
    for e in world.events:
        if e.severity != "info":
            first = warned.get(e.fault, e.t)
            lead = f" The early warning came {e.t - first} s before." if first < e.t else ""
            add(e.t, "detection", e.severity, e.title, f"{e.detail} {e.action}{lead}", "physics")
    for t, system, p in world.warnings:
        add(t, "prediction", "warning", f"{SYSTEMS[system].name}: {p:.0%} chance of an alarm",
            "Early warning from the 60-second model. Not a confirmed fault.", "model")  # fmt: skip

    for t, d in run.decisions:
        if d.kind == "prepare":
            add(t, "prediction", "warning", "Cellular loss predicted",
                f"{d.reason}. The satellite terminal starts now, so it is ready in time.",
                "model")  # fmt: skip
        elif d.kind == "stand_down":
            add(t, "recovery", "info", "Satellite terminal on standby", f"{d.reason}.", "simulated")
        elif d.kind == "lost":
            add(t, "outage", "critical", "No link available", f"{d.reason} and nothing else is "
                "in range. Telemetry is stored on the vehicle.", "simulated")  # fmt: skip
        elif d.old:
            how = (
                f"The vehicle was without a link for {d.gap_s:.0f} s."
                if d.gap_s
                else "No interruption: the new link was ready before the old one closed."
            )
            add(t, "failover", "warning" if d.gap_s else "good",
                f"{_pretty(d.old)} to {_pretty(d.new)}", f"{d.reason}. {how}",
                "simulated")  # fmt: skip
        elif t > 5:
            add(t, "recovery", "good", f"Back online over {_pretty(d.new)}", f"{d.reason}.",
                "simulated")  # fmt: skip

    for t, (before, after) in enumerate(pairwise(world.sky)):
        if after.handoff_ms and run.ticks[t + 1].link == "satellite":
            add(t + 1, "handoff", "info", f"Handed over to {after.serving}",
                f"{before.serving} dropped below the angle limit. Took {after.handoff_ms} ms.",
                "simulated")  # fmt: skip

    for a, b, caught_up in run.outages:
        if b - a >= 8 and not any(e.kind == "outage" and abs(e.t - a) <= 8 for e in out):
            add(a, "outage", "critical", "Telemetry stopped reaching the cloud",
                "The radio link is up. Messages are stored on the vehicle until the service "
                "answers.", "simulated")  # fmt: skip
        if caught_up is not None and b - a >= 5:
            waiting = run.ticks[b - 1].waiting
            add(caught_up, "sync", "good", "Telemetry caught up",
                f"{waiting} stored messages delivered {caught_up - b} s after reconnecting. "
                f"The outage lasted {b - a} s.", "simulated")  # fmt: skip
    for t, title in run.recovered_critical:
        add(t, "sync", "good", "Stored alert delivered",
            f"“{title}” was sent ahead of routine telemetry.", "simulated")  # fmt: skip
    if m.charger_down_at is not None and (found := charger_event(world, run)):
        out += found
    order = {"fault": 0, "prediction": 1, "detection": 2}
    return sorted(out, key=lambda e: (e.t, order.get(e.kind, 3)))


FAULT_LABELS = {
    Fault.COOLING: "Motor coolant pump fades",
    Fault.SENSOR: "Motor temperature sensor glitches",
    Fault.TIRE: "Tire starts to leak",
    Fault.BATTERY: "Battery resistance grows",
    Fault.PACK_HEAT: "Battery starts to overheat",
}


def charger_event(world: World, run: Run) -> list[TimelineEvent]:
    """A planned charger closes. The truck only learns of it once a link is up."""
    at = world.mission.charger_down_at or 0
    here = world.path[at]
    _, stations = load_stations()
    near = sorted(stations, key=lambda s: haversine_m(here, (s.lat, s.lon)))[:12]
    planned = near[0]
    other = next(s for s in near if haversine_m((s.lat, s.lon), (planned.lat, planned.lon)) > 500)
    out = [
        TimelineEvent(at, "fault", "warning", "The next charger goes offline",
                      f"{planned.name} in {planned.city}. Injected: the real station may be fine.",
                      "scripted")
    ]  # fmt: skip
    told = next((t for t in range(at, len(run.ticks)) if run.ticks[t].connected), None)
    if told is None:
        return out
    # Roads are longer than straight lines. A quarter more is a common rule of thumb.
    miles = haversine_m(world.path[told], (other.lat, other.lon)) / M_PER_MI * 1.25
    left = world.range_mi[told]
    late = f" The vehicle heard {told - at} s late because it was offline." if told > at + 2 else ""
    out.append(
        TimelineEvent(told, "recovery", "good" if miles < left else "critical",
                      f"New charging stop: {other.name}",
                      f"About {miles:.0f} miles away in {other.city}, with {left:.0f} miles of "
                      f"range left.{late}", "simulated")
    )  # fmt: skip
    return out


def explain_mission(events: list[TimelineEvent], result: dict[str, Any]) -> str:
    """What happened, in a few sentences, from the results alone. No language model."""
    out = []
    moves = [e for e in events if e.kind == "failover"]
    if moves:
        first = moves[0]
        out.append(f"At {first.t} s the truck moved from {first.title}. {first.detail}")
    if alarm := next((e for e in events if e.kind == "detection"), None):
        out.append(f"At {alarm.t} s the truck reported: {alarm.title.lower()}.")
    if result["offline_s"]:
        out.append(
            f"It could not reach the cloud for {result['offline_s']} s in total and stored up to "
            f"{result['peak_waiting']} messages."
        )
        if result["recovery_s"] is not None:
            out.append(f"Once back, it caught up within {result['recovery_s']} s.")
    else:
        out.append("It never lost contact with the cloud.")
    lost = result["dropped"]
    out.append(
        f"{result['delivered']} of {result['created']} messages arrived"
        + (f", and {lost} were dropped." if lost else ", and none were dropped.")
    )
    return " ".join(out)


def play(mission: Mission, seed: int, policy: Policy | None = None) -> dict[str, Any]:
    """The whole mission as one document that the browser can play, pause and replay."""
    policy = policy or Policy()
    world = build_world(mission, seed)
    runs = {k: run_network(world, p) for k, (_, p) in policies(policy).items()}
    main = runs["predictive" if policy.predictive else "scored"]
    n = mission.seconds
    events, result = timeline(world, main), summarise(main)
    links: dict[str, Any] = {}
    for k in LINK_IDS:
        s = [world.samples[t][k] for t in range(n)]
        links[k] = {
            "name": LINKS[k].name,
            "signal": [round(x.signal, 2) for x in s],
            "latency_ms": [round(x.latency_ms) if x.up else None for x in s],
            "loss_pct": [round(x.loss * 100, 1) if x.up else None for x in s],
            "mbps": [round(x.mbps, 1) for x in s],
        }
    return {
        "id": mission.id,
        "name": mission.name,
        "summary": mission.summary,
        "place": mission.place,
        "seed": seed,
        "seconds": n,
        "speedup": mission.speedup,
        "epoch": mission_epoch(mission, seed),
        "min_elevation": mission.min_elevation,
        "base": mission.id.removesuffix("-custom"),
        "rain": mission.rain,
        "policy": asdict(policy),
        "faults": [asdict(f) for f in mission.network_faults],
        "vehicle_fault": asdict(mission.vehicle_fault) if mission.vehicle_fault else None,
        "links": links,
        "series": {
            "active": [LINK_IDS.index(t.link) if t.link else -1 for t in main.ticks],
            "connected": [int(t.connected) for t in main.ticks],
            "waiting": [t.waiting for t in main.ticks],
            "delivered": [t.accepted for t in main.ticks],
            "risk": [None if r is None else round(r, 3) for r in world.risk],
            "lat": [round(p[0], 5) for p in world.path],
            "lon": [round(p[1], 5) for p in world.path],
            "speed_mph": [round(s) for s in world.speeds],
            "motor_f": [round(x, 1) for x in world.motor_f],
            "motor_expected_f": [round(x, 1) for x in world.motor_expected_f],
            "satellites": [s.in_view for s in world.sky],
            "serving": [s.serving for s in world.sky],
            "elevation": [round(s.elevation) for s in world.sky],
            "range_km": [round(s.range_km) for s in world.sky],
            "seconds_left": [s.seconds_left for s in world.sky],
        },
        "events": [asdict(e) for e in events],
        "result": result,
        "explanation": explain_mission(events, result),
        "comparison": [
            {"id": k, "name": name, **summarise(runs[k])}
            for k, (name, _) in policies(policy).items()
        ],
        "shadow": main.shadow.document(),
    }


@lru_cache(maxsize=48)
def cached_mission(mission_id: str, seed: int) -> dict[str, Any]:
    return play(MISSIONS[mission_id], seed)


# Which mission each truck in the fleet view is driving. Seeds differ, so no two are alike.
FLEET = ("broker", "yosemite", "weather", "mountain", "weather", "handoff",
         "yosemite", "broker", "handoff", "mountain", "recovery", "broker")  # fmt: skip
FLEET_RUNS = DATA.with_name("fleet_network.json")
FLEET_EVENTS: dict[str, tuple[str, tuple[NetworkFault, ...]]] = {
    "none": ("Normal day", ()),
    "broker": ("Message broker down for 2 minutes", (NetworkFault("broker_disconnect", 200, 120),)),
    "cellular": ("Regional cellular outage", (NetworkFault("cellular_outage", 180, 240),)),
    "satellite": ("Satellite service lost", (NetworkFault("satellite_loss", 180, 240),)),
}


@lru_cache(maxsize=1)
def _fleet_runs() -> dict[str, Any]:
    return dict(json.loads(FLEET_RUNS.read_text()))


def fleet_network(event: str) -> dict[str, Any]:
    """Worked out ahead of time by scripts/fleet_runs.py, because twelve drives take seconds and
    never change. A test runs them again and compares."""
    return dict(_fleet_runs()[event])


def run_fleet(event: str) -> dict[str, Any]:
    """Every truck's connection through the same event. Vehicle faults are left out here."""
    title, faults = FLEET_EVENTS[event]
    trucks = []
    for i, base in enumerate(FLEET):
        m = replace(MISSIONS[base], network_faults=faults, vehicle_fault=None, seconds=600,
                    charger_down_at=None)  # fmt: skip
        world = build_world(m, 100 + i)
        run = run_network(world, Policy())
        every = range(0, m.seconds, 5)
        trucks.append(
            {
                "name": f"Truck {101 + i}",
                "place": m.place,
                "active": [LINK_IDS.index(k) if (k := run.ticks[t].link) else -1 for t in every],
                "connected": [int(run.ticks[t].connected) for t in every],
                "waiting": [run.ticks[t].waiting for t in every],
                "risk": [None if (r := world.risk[t]) is None else round(r, 2) for t in every],
                "result": summarise(run),
                "shadow": run.shadow.document(),
            }
        )
    return {
        "event": event,
        "title": title,
        "events": {k: v[0] for k, v in FLEET_EVENTS.items()},
        "step_s": 5,
        "seconds": 600,
        "faults": [asdict(f) for f in faults],
        "links": [LINKS[k].name for k in LINK_IDS],
        "trucks": trucks,
    }


def custom(
    base: str,
    network_faults: list[NetworkFault],
    vehicle_fault: VehicleFault | None,
    min_elevation: float,
    rain: float,
) -> Mission:
    """A mission from the Simulation Lab: a known road with the visitor's own faults."""
    m = MISSIONS[base]
    return replace(
        m,
        id=f"{m.id}-custom",
        network_faults=tuple(network_faults),
        vehicle_fault=vehicle_fault,
        min_elevation=min_elevation,
        rain=rain,
    )
