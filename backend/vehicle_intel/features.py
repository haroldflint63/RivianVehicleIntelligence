"""Turns sensor readings into model inputs, one second at a time.

Training and serving both use this class, so a model never sees inputs in production that
were computed differently in training. It only ever looks backwards, and only at what the
truck's own sensors and monitors report. Fault labels and simulator state are not reachable
from here.
"""

from collections import deque
from dataclasses import dataclass

from .drive import Tracker
from .physics import MPS_PER_MPH
from .simulator import Reading


@dataclass(frozen=True)
class Feature:
    id: str
    label: str
    unit: str
    scale: float = 1.0  # from model units to display units


FEATURES: tuple[Feature, ...] = (
    Feature("motor_excess", "Motor heat above expected", "°F", 1.8),
    Feature("motor_excess_30s", "Heat above expected, last 30 s", "°F", 1.8),
    Feature("motor_excess_trend", "Change in excess heat per minute", "°F", 1.8),
    Feature("motor_margin", "Cooling alarm margin used", "%", 100.0),
    Feature("motor_temp", "Motor temperature above outside", "°F", 1.8),
    Feature("sensor_jumps", "Impossible temperature jumps, last 2 min", ""),
    Feature("tire_drop", "Pressure lost by the lowest tire", "psi"),
    Feature("tire_trend", "Pressure loss per minute", "psi"),
    Feature("pack_ratio", "Battery resistance against expected", "%", 100.0),
    Feature("pack_ratio_trend", "Resistance change per minute", "%", 100.0),
    Feature("current_swing", "Variation in current, last minute", "A"),
    Feature("pack_temp", "Battery warmth above outside", "°F", 1.8),
    Feature("speed", "Average speed, last minute", "mph", 1 / MPS_PER_MPH),
    Feature("power", "Average power, last minute", "kW"),
    Feature("grade", "Average climb, last minute", "%", 100.0),
    Feature("outside", "Outside temperature", "°C"),
    Feature("charge", "Battery charge", "%", 100.0),
)
FEATURE_IDS = tuple(f.id for f in FEATURES)
READY_S = 180  # the monitors are still learning this truck before then


def _mean(values: list[float]) -> float:
    return sum(values) / len(values)


class FeatureTracker:
    def __init__(self) -> None:
        self._rows: deque[tuple[float, ...]] = deque(maxlen=60)
        self._jumps: deque[int] = deque()

    def update(self, r: Reading, tracker: Tracker) -> None:
        baseline = tracker.thermal.baseline_c
        accepted = tracker.thermal.accepted_c
        if abs(r.motor_temp_c - accepted) > tracker.thermal.MAX_STEP_C:
            self._jumps.append(r.t)
        while self._jumps and r.t - self._jumps[0] > 120:
            self._jumps.popleft()
        self._rows.append(
            (
                0.0 if baseline is None else accepted - baseline,
                max(tracker.tires.drops_psi),
                tracker.pack.ratio,
                r.current_a,
                r.speed_mps,
                r.power_w / 1000,
                r.grade,
            )
        )
        self._last = (r, accepted, tracker.thermal.margin_used)

    def vector(self) -> list[float]:
        """In the order of FEATURES."""
        r, accepted, margin = self._last
        excess, drop, ratio, current, speed, power, grade = (
            list(c) for c in zip(*self._rows, strict=True)
        )
        half = max(1, len(excess) // 2)

        def trend(values: list[float]) -> float:
            """Last half minute against the one before, as a change per minute."""
            return 2 * (_mean(values[half:] or values) - _mean(values[:half]))

        mean_current = _mean(current)
        return [
            excess[-1],
            _mean(excess[-30:]),
            trend(excess),
            margin,
            accepted - r.outside_c,
            float(len(self._jumps)),
            drop[-1],
            trend(drop),
            ratio[-1],
            trend(ratio),
            _mean([(c - mean_current) ** 2 for c in current]) ** 0.5,
            r.pack_temp_c - r.outside_c,
            _mean(speed),
            _mean(power),
            _mean(grade),
            r.outside_c,
            r.soc,
        ]
