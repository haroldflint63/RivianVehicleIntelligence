"""Simulated radio links, and the connection manager that chooses between them.

Link quality is simulated. The typical figures in `LINKS` are assumptions chosen to be plausible;
they are not measurements of any carrier or of Amazon Leo. The one real input is orbital geometry,
which decides when a satellite is overhead and how far its signal has to travel.

The manager never sees the simulation's hidden state. It gets the same noisy samples a modem
would report, which is what makes its mistakes, and its predictions, meaningful.
"""

import math
import random
from bisect import bisect_right
from collections import deque
from dataclasses import dataclass, field
from typing import Literal

from .satellites import LIGHT_KM_S, Observer, Pass, Satellite, position

LinkId = Literal["5g", "lte", "wifi", "satellite"]
CELLULAR: tuple[LinkId, ...] = ("5g", "lte")


@dataclass(frozen=True)
class LinkSpec:
    id: LinkId
    name: str
    latency_ms: float  # round trip
    jitter_ms: float
    loss: float
    mbps: float
    watts: float
    attach_s: float  # time to bring the link up


# Assumptions, not measurements.
LINKS: dict[LinkId, LinkSpec] = {
    s.id: s
    for s in (
        LinkSpec("5g", "5G", 28, 5, 0.002, 180, 3.5, 1.0),
        LinkSpec("lte", "LTE", 55, 10, 0.004, 35, 2.5, 1.0),
        LinkSpec("wifi", "Wi-Fi", 14, 3, 0.002, 120, 1.2, 2.0),
        LinkSpec("satellite", "LEO satellite", 22, 7, 0.006, 80, 75, 14.0),
    )
}
SATELLITE_WARM_S = 1.0  # attach time once the terminal is powered and pointed
SATELLITE_STANDBY_W = 25.0
USABLE = 0.15  # signal below this carries nothing
DETECT_S = 3  # missed probes before a link is declared dead
PROBE_NOISE = 0.015


FaultKind = Literal[
    "cellular_outage",
    "satellite_loss",
    "high_latency",
    "packet_loss",
    "broker_disconnect",
    "backend_down",
    "gps_loss",
]
FAULT_NAMES: dict[FaultKind, str] = {
    "cellular_outage": "Cellular outage",
    "satellite_loss": "Satellite link lost",
    "high_latency": "High latency",
    "packet_loss": "Packet loss",
    "broker_disconnect": "Message broker disconnected",
    "backend_down": "Backend interruption",
    "gps_loss": "GPS signal lost",
}


@dataclass(frozen=True)
class NetworkFault:
    kind: FaultKind
    at: int
    duration: int

    def active(self, t: int) -> bool:
        return self.at <= t < self.at + self.duration


@dataclass(frozen=True)
class Zone:
    """A stretch of road with similar coverage. Signals are 0 to 1."""

    seconds: int
    nr: float  # 5G
    lte: float
    horizon: float = 0.0  # degrees of sky blocked by terrain
    wifi: float = 0.0


@dataclass(frozen=True)
class Sample:
    """What the modem reports for one link in one second."""

    up: bool
    signal: float
    latency_ms: float
    jitter_ms: float
    loss: float
    mbps: float


DOWN = Sample(False, 0.0, 0.0, 0.0, 1.0, 0.0)


@dataclass(frozen=True)
class Sky:
    """The satellite serving the vehicle in one second, if any."""

    in_view: int
    serving: str | None
    elevation: float
    azimuth: float
    range_km: float
    seconds_left: int  # until the serving satellite drops too low, from its orbit alone
    handoff_ms: int  # over 0 in the second it changes to another satellite


NO_SKY = Sky(0, None, 0.0, 0.0, 0.0, 0, 0)


def cellular_signals(zones: list[Zone], seconds: int, rng: random.Random) -> list[list[float]]:
    """5G and LTE signal for every second: coverage changes gradually, with fading on top."""
    starts, at = [], 0
    for z in zones:
        starts.append(at)
        at += z.seconds
    out: list[list[float]] = []
    for which in ("nr", "lte"):
        level = getattr(zones[0], which)
        slow, fast, series = 0.0, 0.0, []
        for t in range(seconds):
            zone = zones[max(0, bisect_right(starts, t) - 1)]
            level += (getattr(zone, which) - level) / 22.0
            slow += -slow / 25.0 + rng.gauss(0.0, 0.016)
            fast += -fast / 3.0 + rng.gauss(0.0, 0.02)
            series.append(max(0.0, min(1.0, level + slow + fast)))
        out.append(series)
    return out


def registered(signal: list[float]) -> list[float]:
    """A modem that loses the network needs a clearly better signal, for a few seconds, before
    it registers again. Until then the signal is no use, so it reads as zero."""
    out, attached, good = [], signal[0] >= USABLE, 0
    for s in signal:
        if attached:
            attached, good = s >= USABLE, 0
        else:
            good = good + 1 if s >= USABLE + 0.07 else 0
            attached = good >= 5
        out.append(s if attached else 0.0)
    return out


def track_sky(
    found: list[Pass],
    path: list[tuple[float, float]],
    epoch: float,
    min_elevation: float,
    horizon: list[float],
    rng: random.Random,
) -> list[Sky]:
    """Follows the serving satellite second by second, changing only when it has to."""
    times = {p.satellite.name: p for p in found}
    serving: Satellite | None = None
    out: list[Sky] = []
    for t, (lat, lon) in enumerate(path):
        now = epoch + t
        here = Observer(lat, lon)
        limit = max(min_elevation, horizon[t])
        views = []
        for p in found:
            if p.rise - 5 <= now <= p.set + 5 and (at := position(p.satellite, now)):
                look = here.look(at)
                if look.elevation >= limit:
                    views.append((p.satellite, look))
        if not views:
            serving = None
            out.append(NO_SKY)
            continue
        handoff = 0
        current = next((v for v in views if serving and v[0].name == serving.name), None)
        if current is None:
            current = max(views, key=lambda v: v[1].elevation)
            if serving is not None:
                handoff = rng.randint(120, 600)
            serving = current[0]
        look = current[1]
        left = max(0, round(times[current[0].name].set - now))
        out.append(
            Sky(
                len(views),
                current[0].name,
                look.elevation,
                look.azimuth,
                look.range_km,
                left,
                handoff,
            )
        )
    return out


def _cellular_sample(
    spec: LinkSpec, signal: float, latency: float, loss: float, rng: random.Random
) -> Sample:
    if signal < USABLE:
        return DOWN
    weak = 1.0 - min(1.0, signal / 0.6)
    return Sample(
        True,
        max(0.0, min(1.0, signal + rng.gauss(0.0, PROBE_NOISE))),
        (spec.latency_ms * (1 + 3 * weak**2) + abs(rng.gauss(0, spec.jitter_ms))) * latency,
        spec.jitter_ms * (1 + 5 * weak**2) * latency,
        min(0.95, spec.loss + 0.35 * weak**3 + loss),
        spec.mbps * min(1.0, signal / 0.8) ** 1.5 / latency,
    )


def link_samples(
    t: int,
    nr: float,
    lte: float,
    wifi: float,
    sky: Sky,
    rain: float,
    faults: list[NetworkFault],
    rng: random.Random,
) -> dict[LinkId, Sample]:
    """The state of every link in one second."""
    on = {f.kind for f in faults if f.active(t)}
    latency = 6.0 if "high_latency" in on else 1.0
    loss = 0.18 if "packet_loss" in on else 0.0
    out: dict[LinkId, Sample] = {
        "5g": _cellular_sample(LINKS["5g"], nr, latency, loss, rng),
        "lte": _cellular_sample(LINKS["lte"], lte, latency, loss, rng),
        "wifi": _cellular_sample(LINKS["wifi"], wifi, latency, loss, rng),
        "satellite": DOWN,
    }
    if sky.serving and "satellite_loss" not in on:
        spec = LINKS["satellite"]
        # Up and down again, there and back: four trips. The rest is processing time.
        travel = 4 * sky.range_km / LIGHT_KM_S * 1000
        high = math.sin(math.radians(sky.elevation))
        signal = max(0.0, min(1.0, 0.35 + 0.6 * high - 0.35 * rain))
        out["satellite"] = Sample(
            True,
            signal,
            (spec.latency_ms + travel + abs(rng.gauss(0, spec.jitter_ms))) * latency
            + sky.handoff_ms,
            spec.jitter_ms * latency,
            min(0.95, spec.loss + 0.06 * rain + loss + (0.3 if sky.handoff_ms else 0.0)),
            spec.mbps * signal / latency,
        )
    return out


def fault_factor(fault: NetworkFault, t: int) -> float:
    """A cellular outage is driving out of coverage, so the signal fades over 45 seconds."""
    if t < fault.at:
        return 1.0
    if t < fault.at + fault.duration:
        return max(0.0, 1.0 - (t - fault.at) / 45.0)
    return min(1.0, (t - fault.at - fault.duration) / 12.0)


# --- predicting the loss of cellular ----------------------------------------------------------

SIGNAL_FEATURES: tuple[tuple[str, str], ...] = (
    ("signal", "Signal now"),
    ("signal_avg_10s", "Average signal, last 10 s"),
    ("signal_trend_10s", "Signal trend, last 10 s"),
    ("signal_trend_30s", "Signal trend, last 30 s"),
    ("signal_low_30s", "Lowest signal, last 30 s"),
    ("signal_spread_30s", "Signal variation, last 30 s"),
    ("loss_avg_10s", "Packet loss, last 10 s"),
    ("latency_rise", "Latency compared with the last minute"),
    ("other_link", "Signal on the other cellular network"),
)
HISTORY_S = 60


def _slope(values: list[float]) -> float:
    n = len(values)
    if n < 3:
        return 0.0
    mid = (n - 1) / 2
    return sum((i - mid) * v for i, v in enumerate(values)) / (n * (n * n - 1) / 12)


class SignalHistory:
    """Turns modem samples into model inputs. Used for training and in the simulator, so the two
    cannot drift apart. Sees only what has already happened."""

    def __init__(self) -> None:
        self._best: deque[float] = deque(maxlen=HISTORY_S)
        self._loss: deque[float] = deque(maxlen=10)
        self._latency: deque[float] = deque(maxlen=HISTORY_S)

    def update(self, samples: dict[LinkId, Sample]) -> list[float] | None:
        """None when cellular is already down, since there is nothing left to predict."""
        links = sorted((samples[k] for k in CELLULAR), key=lambda s: -s.signal)
        best = links[0]
        self._best.append(best.signal)
        if not best.up:
            return None
        self._loss.append(best.loss)
        self._latency.append(best.latency_ms)
        recent = list(self._best)
        last10, last30 = recent[-10:], recent[-30:]
        mean30 = sum(last30) / len(last30)
        usual = sorted(self._latency)[len(self._latency) // 2]
        return [
            best.signal,
            sum(last10) / len(last10),
            _slope(last10),
            _slope(last30),
            min(last30),
            math.sqrt(sum((x - mean30) ** 2 for x in last30) / len(last30)),
            sum(self._loss) / len(self._loss),
            best.latency_ms / usual,
            links[1].signal,
        ]


def straight_line_seconds(x: list[float]) -> float:
    """The simple rule the model has to beat: extend the trend and see when it hits the limit."""
    level, slope = x[1], x[3]
    return (level - USABLE) / -slope if slope < -1e-4 else math.inf


# --- choosing a link --------------------------------------------------------------------------


@dataclass(frozen=True)
class Policy:
    """What the connection manager cares about, and how reluctant it is to change its mind."""

    latency: float = 0.25
    reliability: float = 0.35
    bandwidth: float = 0.15
    energy: float = 0.10
    quality: float = 0.15
    margin: float = 0.06  # how much better another link must score
    hold_s: int = 5  # and for how long
    dwell_s: int = 12  # least time on a link before leaving it by choice
    predictive: bool = True
    warn_at: float = 0.5
    satellite: bool = True


@dataclass(frozen=True)
class Decision:
    kind: Literal["switch", "lost", "prepare", "stand_down"]
    old: LinkId | None
    new: LinkId | None
    reason: str
    gap_s: float = 0.0  # time without a working link because of this change


def score(link: LinkId, s: Sample, policy: Policy, risk: float = 0.0) -> float:
    """0 to 1. `risk` is the predicted chance of losing cellular soon."""
    if not s.up:
        return 0.0
    total = (
        policy.latency + policy.reliability + policy.bandwidth + policy.energy + policy.quality
    ) or 1.0  # fmt: skip
    reliable = (1.0 - s.loss) ** 12 * (1.0 - (risk if link in CELLULAR else 0.0))
    return (
        policy.latency * math.exp(-s.latency_ms / 150)
        + policy.reliability * reliable
        + policy.bandwidth * min(1.0, math.log10(1 + s.mbps) / math.log10(181))
        + policy.energy * (1.0 - LINKS[link].watts / 90)
        + policy.quality * s.signal
    ) / total


@dataclass
class ConnectionManager:
    """Keeps one active link. Changes by choice only when another is clearly and steadily better,
    and at once when the active one dies."""

    policy: Policy
    active: LinkId | None = None
    ready_at: float = 0.0  # when the active link can carry data
    warm: bool = False  # the satellite terminal is powered and pointed
    scores: dict[LinkId, float] = field(default_factory=dict)
    _since: int = 0
    _missed: int = 0
    _better: dict[LinkId, int] = field(default_factory=dict)
    _warm_from: int = 0
    _calm: int = 0
    _warned: bool = False
    _lost_at: float | None = None

    def usable(self, t: float) -> bool:
        return self.active is not None and t >= self.ready_at

    def step(self, t: int, samples: dict[LinkId, Sample], forecast: float | None) -> list[Decision]:
        """`forecast` is the chance of losing cellular soon, or None if it is already gone."""
        seen = {k: s for k, s in samples.items() if self.policy.satellite or k != "satellite"}
        risk = forecast if self.policy.predictive and forecast is not None else 0.0
        self.scores = {k: score(k, s, self.policy, risk) for k, s in seen.items()}
        out: list[Decision] = []
        if self.policy.satellite and forecast is not None:
            out = self._prepare(t, risk)

        up = [k for k, s in seen.items() if s.up]
        if self.active is not None and not seen[self.active].up:
            self._missed += 1
            if self._lost_at is None:
                self._lost_at = t
            if self._missed < DETECT_S:
                return out
            old: LinkId | None = self.active
            self.active = None
            if not up:
                out.append(Decision("lost", old, None, f"{_name(old)} stopped responding"))
        else:
            self._missed = 0
            if self.active is not None and t >= self.ready_at:
                self._lost_at = None
            old = self.active

        if self.active is None:
            if up:
                self._lost_at = t if self._lost_at is None else self._lost_at
                best = max(up, key=lambda k: self.scores[k])
                why = f"{_name(old)} stopped responding" if old else "A link came back into range"
                out.append(self._take(t, old, best, why, self._lost_at))
            return out

        best = max(up, key=lambda k: self.scores[k])
        better = self.scores[best] - self.scores[self.active] > self.policy.margin
        self._better = {best: self._better.get(best, 0) + 1} if better else {}
        if (
            better
            and self._better[best] >= self.policy.hold_s
            and t - self._since >= self.policy.dwell_s
            and (best != "satellite" or not self._needs_warming(t))
        ):
            why = self._why(self.active, best, seen, risk)
            out.append(self._take(t, self.active, best, why, None))
        return out

    def _needs_warming(self, t: int) -> bool:
        """By choice, never move to a satellite terminal that is still starting."""
        if not self.warm:
            self.warm, self._warm_from = True, t
        return t - self._warm_from < LINKS["satellite"].attach_s

    def _prepare(self, t: int, risk: float) -> list[Decision]:
        if risk >= self.policy.warn_at:
            self._calm = 0
            if not self.warm:
                self.warm, self._warm_from = True, t
            if not self._warned and self.active != "satellite":
                self._warned = True
                return [
                    Decision(
                        "prepare",
                        self.active,
                        "satellite",
                        f"{risk:.0%} chance of losing cellular within 60 s",
                    )
                ]
        elif self.active != "satellite" and self.warm:
            self._calm += 1
            if self._calm > 60:
                self.warm, self._warned, self._calm = False, False, 0
                return [Decision("stand_down", self.active, None, "Cellular has been steady")]
        return []

    def _take(
        self, t: int, old: LinkId | None, new: LinkId, why: str, lost_at: float | None
    ) -> Decision:
        attach = LINKS[new].attach_s
        if new == "satellite":
            if self.warm:
                attach = max(SATELLITE_WARM_S, attach - (t - self._warm_from))
            else:
                self.warm, self._warm_from = True, t
        # Leaving a working link by choice keeps it open until the new one is ready.
        self.ready_at = t if lost_at is None else t + attach
        gap = 0.0 if lost_at is None or old is None else self.ready_at - lost_at
        self.active, self._since, self._missed, self._better = new, t, 0, {}
        return Decision("switch", old, new, why, gap)

    def _why(self, old: LinkId, new: LinkId, seen: dict[LinkId, Sample], risk: float) -> str:
        a, b = seen[old], seen[new]
        if old in CELLULAR and new == "satellite" and risk >= 0.3:
            return f"{risk:.0%} chance of losing cellular within 60 s"
        gains = {
            f"less packet loss ({a.loss:.1%} to {b.loss:.1%})": self.policy.reliability
            * ((1 - b.loss) ** 12 - (1 - a.loss) ** 12),
            f"lower latency ({a.latency_ms:.0f} to {b.latency_ms:.0f} ms)": self.policy.latency
            * (math.exp(-b.latency_ms / 150) - math.exp(-a.latency_ms / 150)),
            "lower power use": self.policy.energy * (LINKS[old].watts - LINKS[new].watts) / 90,
            f"stronger signal ({a.signal:.0%} to {b.signal:.0%})": self.policy.quality
            * (b.signal - a.signal),
        }
        return "Better score, mainly " + max(gains, key=lambda k: gains[k])

    @property
    def watts(self) -> float:
        used = LINKS[self.active].watts if self.active else 0.0
        return used + (SATELLITE_STANDBY_W if self.warm and self.active != "satellite" else 0.0)


def _name(link: LinkId | None) -> str:
    return LINKS[link].name if link else "No link"
