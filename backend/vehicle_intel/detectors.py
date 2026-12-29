"""Fault detectors.

`ZScoreBaseline` is the detector this project originally shipped with. It is kept so the
benchmark can show what replacing it bought.

The others compare each sensor with what physics says it should read, and alarm on the
difference. That is what separates "hot because we are climbing" from "hot because the
coolant pump died". They are deterministic and never call a language model.
"""

import math
from collections import deque
from dataclasses import dataclass, field
from typing import Protocol

from . import physics
from .simulator import Fault, Reading
from .spec import R1T_LIKE, VehicleSpec

TIRE_NAMES = ("front left", "front right", "rear left", "rear right")


def c_to_f(c: float) -> float:
    return c * 9.0 / 5.0 + 32.0


@dataclass(frozen=True)
class Event:
    t: int
    code: str
    severity: str  # info | warning | critical
    title: str
    detail: str
    action: str
    fault: Fault  # which fault the detector is claiming; NONE for advisories
    evidence: dict[str, float | str] = field(default_factory=dict)


class Detector(Protocol):
    def update(self, r: Reading) -> Event | None: ...


class ZScoreBaseline:
    """Original detector: rolling z-score on motor temperature, 15 s cooldown."""

    WINDOW, THRESHOLD, COOLDOWN = 20, 2.5, 15

    def __init__(self) -> None:
        self._window: deque[float] = deque(maxlen=self.WINDOW)
        self._last_alert = -self.COOLDOWN

    def update(self, r: Reading) -> Event | None:
        self._window.append(r.motor_temp_c)
        n = len(self._window)
        if n < 5:
            return None
        mean = sum(self._window) / n
        std = math.sqrt(sum((x - mean) ** 2 for x in self._window) / n)
        if std < 0.01:
            return None
        z = abs(r.motor_temp_c - mean) / std
        if z < self.THRESHOLD or r.t - self._last_alert < self.COOLDOWN:
            return None
        self._last_alert = r.t
        return Event(
            r.t,
            "ZSCORE",
            "critical",
            "Motor temperature anomaly",
            f"z = {z:.2f}",
            "Inspect immediately.",
            Fault.COOLING,
            {"z": round(z, 2)},
        )


class MotorThermalMonitor:
    """Tracks a thermal model of the motor beside the real sensor.

    1. A jump faster than the motor's heat capacity allows is a sensor fault. The reading
       is rejected so it cannot poison the thermal check.
    2. The gap between accepted readings and the model feeds a one-sided CUSUM, which
       ignores small bias but accumulates a slow, persistent rise.
    """

    MAX_STEP_C = 8.0
    LEARN_S = 180

    def __init__(
        self, spec: VehicleSpec = R1T_LIKE, slack_c: float = 5.0, alarm: float = 250.0
    ) -> None:
        self._spec = spec
        self._slack_c = slack_c  # gap that is always tolerated
        self._alarm = alarm  # degree-seconds above the slack
        self.expected_c: float | None = None
        self._last_good = 0.0
        self._bias = 0.0
        self._bias_n = 0
        self._cusum = 0.0
        self._recent: deque[float] = deque(maxlen=60)
        self._sensor_reported = False
        self._thermal_reported = False

    @property
    def baseline_c(self) -> float | None:
        """What the sensor should read, including what was learned about this truck."""
        return None if self.expected_c is None else self.expected_c + self._bias

    @property
    def accepted_c(self) -> float:
        """Last reading that was physically possible."""
        return self._last_good

    @property
    def margin_used(self) -> float:
        """0 is quiet, 1 is the alarm level."""
        return min(1.0, self._cusum / self._alarm)

    def update(self, r: Reading) -> Event | None:
        s = self._spec
        if self.expected_c is None:
            self.expected_c = self._last_good = r.motor_temp_c
            return None

        load = physics.road_load(s, r.speed_mps, r.accel_mps2, r.grade, r.outside_c)
        heat = abs(load.total * r.speed_mps) * s.motor_loss_fraction + 300.0
        cooled = s.motor_cooling_w_per_k * (self.expected_c - (r.outside_c + 12.0))
        self.expected_c += (heat - cooled) / s.motor_heat_capacity_j_per_k

        jump = r.motor_temp_c - self._last_good
        if abs(jump) > self.MAX_STEP_C:
            if self._sensor_reported:
                return None
            self._sensor_reported = True
            return Event(
                r.t,
                "SENS-01",
                "warning",
                "Motor temperature sensor is unreliable",
                f"The reading jumped {abs(jump) * 9 / 5:.0f} °F in one second. A motor this heavy "
                "cannot heat that fast, so the sensor is wrong, not the motor.",
                "Keep driving. Have the sensor and its connector checked at the next service.",
                Fault.SENSOR,
                {
                    "jump_f": round(jump * 9 / 5, 1),
                    "last_good_f": round(c_to_f(self._last_good), 1),
                },
            )
        self._last_good = r.motor_temp_c
        self._recent.append(r.motor_temp_c)

        gap = r.motor_temp_c - self.expected_c
        if r.t < self.LEARN_S:
            # Learn how this truck differs from the nominal model.
            self._bias_n += 1
            self._bias += (gap - self._bias) / min(self._bias_n, 60)
            return None

        excess = gap - self._bias
        self._cusum = max(0.0, self._cusum + excess - self._slack_c)
        if self._cusum < self._alarm or self._thermal_reported:
            return None
        self._thermal_reported = True
        rise = (self._recent[-1] - self._recent[0]) / max(1, len(self._recent) - 1)
        evidence: dict[str, float | str] = {
            "measured_f": round(c_to_f(r.motor_temp_c), 1),
            "expected_f": round(c_to_f(self.expected_c + self._bias), 1),
            "above_expected_f": round(excess * 9 / 5, 1),
        }
        outlook = ""
        if rise > 0.005:
            minutes = max(0.0, (s.motor_limit_c - r.motor_temp_c) / rise / 60.0)
            evidence["minutes_to_limit"] = round(minutes, 1)
            outlook = (
                f" At this rate it reaches the {c_to_f(s.motor_limit_c):.0f} °F power limit "
                f"in about {minutes:.0f} min."
            )
        return Event(
            r.t,
            "THERM-01",
            "critical",
            "Motor cooling is failing",
            f"The motor is {excess * 9 / 5:.0f} °F hotter than this drive explains.{outlook}",
            "Ease off, avoid climbs and towing, and get the coolant pump checked today.",
            Fault.COOLING,
            evidence,
        )


class TirePressureMonitor:
    """Compares each tire with the other three, so warm-up does not hide a leak."""

    LEARN_S = 60
    ALARM_PSI = 1.8

    def __init__(self) -> None:
        self._offsets = [0.0] * 4
        self._smooth = [0.0] * 4
        self._reported = False

    @property
    def drops_psi(self) -> tuple[float, ...]:
        """Pressure each tire has lost relative to the others."""
        return tuple(-x for x in self._smooth)

    @property
    def margin_used(self) -> float:
        return min(1.0, max(0.0, *self.drops_psi) / self.ALARM_PSI)

    def update(self, r: Reading) -> Event | None:
        for i, psi in enumerate(r.tires_psi):
            others = sorted(p for j, p in enumerate(r.tires_psi) if j != i)
            delta = psi - others[1]
            if r.t < self.LEARN_S:
                self._offsets[i] += (delta - self._offsets[i]) / (r.t + 1)
            else:
                self._smooth[i] += (delta - self._offsets[i] - self._smooth[i]) * 0.15
        worst = min(range(4), key=lambda i: self._smooth[i])
        if self._reported or r.t < self.LEARN_S or self._smooth[worst] > -self.ALARM_PSI:
            return None
        self._reported = True
        return Event(
            r.t,
            "TIRE-01",
            "warning",
            f"Slow leak, {TIRE_NAMES[worst]} tire",
            f"It has lost {-self._smooth[worst]:.1f} psi relative to the other three and now "
            f"reads {r.tires_psi[worst]:.0f} psi.",
            "Slow down and add air at the next stop. Check the tread for a puncture.",
            Fault.TIRE,
            {
                "tire": TIRE_NAMES[worst],
                "psi": round(r.tires_psi[worst], 1),
                "lost_psi": round(-self._smooth[worst], 1),
            },
        )


class PackResistanceMonitor:
    """Estimates internal resistance from how far voltage sags as current changes.

    Uses exponentially weighted regression of voltage sag on current, then compares the
    slope with the value expected at the current pack temperature.
    """

    FORGET = 1.0 / 90.0
    ALARM_RATIO = 1.35
    HOLD_S = 20

    def __init__(self, spec: VehicleSpec = R1T_LIKE) -> None:
        self._spec = spec
        self._mi = self._ms = self._var = self._cov = 0.0
        self._held = 0
        self.ratio = 1.0
        self._reported = False

    @property
    def margin_used(self) -> float:
        return min(1.0, max(0.0, (self.ratio - 1.0) / (self.ALARM_RATIO - 1.0)))

    def update(self, r: Reading) -> Event | None:
        sag = physics.open_circuit_voltage(self._spec, r.soc) - r.voltage_v
        a = max(self.FORGET, 1.0 / (r.t + 1))
        di, ds = r.current_a - self._mi, sag - self._ms
        self._mi += a * di
        self._ms += a * ds
        self._var = (1 - a) * (self._var + a * di * di)
        self._cov = (1 - a) * (self._cov + a * di * ds)
        # Steady cruising carries almost no information about resistance.
        if r.t < 90 or self._var < 200.0:
            return None
        self.ratio = (self._cov / self._var) / physics.pack_resistance(self._spec, r.pack_temp_c)
        self._held = self._held + 1 if self.ratio > self.ALARM_RATIO else 0
        if self._held < self.HOLD_S or self._reported:
            return None
        self._reported = True
        return Event(
            r.t,
            "BATT-01",
            "warning",
            "Battery resistance is higher than normal",
            f"Voltage sags {self.ratio * 100 - 100:.0f}% more under load than it should at this "
            "temperature. That points to weak cells or a poor high-voltage connection.",
            "Avoid hard acceleration and fast charging until the pack is tested.",
            Fault.BATTERY,
            {
                "resistance_pct_of_expected": round(self.ratio * 100),
                "pack_temp_f": round(c_to_f(r.pack_temp_c), 1),
            },
        )


class PackThermalMonitor:
    """Compares how fast the pack warms with how fast its own current should warm it."""

    WINDOW_S = 60
    ALARM_C = 1.2  # unexplained rise over the window
    HOLD_S = 5

    def __init__(self, spec: VehicleSpec = R1T_LIKE) -> None:
        self._spec = spec
        self._temps: deque[float] = deque(maxlen=self.WINDOW_S + 1)
        self._explained: deque[float] = deque(maxlen=self.WINDOW_S)
        self._smooth: float | None = None
        self._held = 0
        self._reported = False

    def update(self, r: Reading) -> Event | None:
        s = self._smooth
        self._smooth = r.pack_temp_c if s is None else s + (r.pack_temp_c - s) * 0.1
        self._temps.append(self._smooth)
        resistance = physics.pack_resistance(self._spec, r.pack_temp_c)
        heat = physics.pack_heat(r.current_a, resistance, r.pack_temp_c)
        self._explained.append(heat / physics.PACK_J_PER_K)
        if self._reported or len(self._temps) <= self.WINDOW_S:
            return None
        rise = self._temps[-1] - self._temps[0]
        extra = rise - sum(self._explained)
        self._held = self._held + 1 if extra > self.ALARM_C else 0
        if self._held < self.HOLD_S:
            return None
        self._reported = True
        return Event(
            r.t,
            "BATT-02",
            "critical",
            "Battery is heating without a cause",
            f"The pack warmed {rise * 9 / 5:.1f} °F in a minute. The power it delivered explains "
            f"only {sum(self._explained) * 9 / 5:.1f} °F of that.",
            "Stop somewhere safe and open, get everyone out, and call for service.",
            Fault.PACK_HEAT,
            {
                "pack_temp_f": round(c_to_f(r.pack_temp_c), 1),
                "unexplained_f_per_min": round(extra * 9 / 5, 1),
            },
        )


class ColdPackAdvisor:
    """Not a fault: a cold pack charges slowly, so suggest warming it first."""

    def __init__(self) -> None:
        self._reported = False

    def update(self, r: Reading) -> Event | None:
        if self._reported or r.t < 20 or r.pack_temp_c > 5.0:
            return None
        self._reported = True
        return Event(
            r.t,
            "COLD-01",
            "info",
            "Battery is cold",
            f"The pack is at {c_to_f(r.pack_temp_c):.0f} °F. Regen and fast charging are limited "
            "until it warms up.",
            "Set a charger as your destination so the truck warms the pack on the way.",
            Fault.NONE,
            {"pack_temp_f": round(c_to_f(r.pack_temp_c), 1)},
        )
