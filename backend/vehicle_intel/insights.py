"""Health, early warnings and explanations for one drive.

The physics detectors decide what is wrong. The models here only estimate how likely one of
those alarms is in the next minute or two, and never change or silence an alert.
"""

import json
from dataclasses import dataclass
from functools import lru_cache
from typing import Any

from .detectors import Event, c_to_f
from .drive import Drive, Tracker
from .features import FEATURES, READY_S, FeatureTracker
from .simulator import Fault
from .trees import Forest, sigmoid
from .trip import DATA

STEP_S = 5
HORIZONS = (30, 60, 120)
MAIN_HORIZON = 60
MODELS_FILE = DATA.with_name("models.json")
REPORT_FILE = DATA.with_name("model_report.json")


@dataclass(frozen=True)
class System:
    id: str
    name: str
    fault: Fault
    alternatives: tuple[str, ...]
    next_step: str


SYSTEMS: dict[str, System] = {
    s.id: s
    for s in (
        System(
            "cooling",
            "Motor cooling",
            Fault.COOLING,
            (
                "A blocked radiator or low coolant would look the same as a failing pump.",
                "A slowly drifting temperature sensor could also read high. A sudden jump would "
                "point to the sensor instead.",
                "Towing or a heavy load adds heat this model does not know about.",
            ),
            "Drive gently for two minutes. If the gap to the expected temperature keeps growing, "
            "check coolant level, then pump operation.",
        ),
        System(
            "tire",
            "Tires",
            Fault.TIRE,
            (
                "One tire in direct sun warms and gains pressure, which makes the others look low.",
                "A faulty pressure sensor can drift without any air being lost.",
            ),
            "Check the lowest tire with a gauge and compare it with this reading.",
        ),
        System(
            "battery",
            "Battery",
            Fault.BATTERY,
            (
                "A loose or corroded high-voltage connection adds resistance just like weak cells.",
                "A pack colder than its sensor reports would sag more than expected.",
            ),
            "Repeat the check with a warm battery. If the resistance stays high, test the pack "
            "and its connections.",
        ),
    )
}


@dataclass(frozen=True)
class AlarmModel:
    forest: Forest
    a: float
    b: float
    threshold: float

    def probability(self, x: list[float]) -> float:
        return sigmoid(self.a * self.forest.raw(x) + self.b)


@lru_cache(maxsize=1)
def load_models() -> tuple[dict[str, dict[int, AlarmModel]], dict[str, tuple[Forest, float]]]:
    raw = json.loads(MODELS_FILE.read_text())
    if tuple(raw["features"]) != tuple(f.id for f in FEATURES):
        raise RuntimeError("models.json was trained on different features. Run ml/train.py.")
    alarms = {
        system: {
            int(h): AlarmModel(Forest.load(m), m["a"], m["b"], m["threshold"])
            for h, m in horizons.items()
        }
        for system, horizons in raw["alarms"].items()
    }
    forecasts = {k: (Forest.load(m), m["p90_error"]) for k, m in raw["forecasts"].items()}
    return alarms, forecasts


@lru_cache(maxsize=1)
def model_report() -> dict[str, Any]:
    report: dict[str, Any] = json.loads(REPORT_FILE.read_text())
    return report


@dataclass(frozen=True)
class Moment:
    t: int
    x: list[float]
    margins: dict[str, float]
    motor_c: float


def moments(drive: Drive) -> list[Moment]:
    """Model inputs every few seconds, from readings up to that second only."""
    tracker, features, out = Tracker(), FeatureTracker(), []
    for r in drive.readings:
        tracker.update(r)
        features.update(r, tracker)
        if r.t % STEP_S == 0 and r.t >= READY_S:
            margins = {
                "cooling": tracker.thermal.margin_used,
                "tire": tracker.tires.margin_used,
                "battery": tracker.pack.margin_used,
            }
            out.append(Moment(r.t, features.vector(), margins, tracker.thermal.accepted_c))
    return out


def alarm_times(events: list[Event]) -> dict[str, int]:
    return {s.id: e.t for s in SYSTEMS.values() for e in events if e.fault is s.fault}


def system_health(margin: float, alert: Event | None) -> int:
    """100 is no sign of trouble. An unconfirmed trend costs at most 40 points, and the first
    quarter of the margin is normal variation."""
    if alert:
        return 20 if alert.severity == "critical" else 50
    return round(100 - 40 * max(0.0, margin - 0.25) / 0.75)


def insights(drive: Drive) -> dict[str, Any]:
    alarms, forecasts = load_models()
    rows = moments(drive)
    fired = alarm_times(drive.events)
    alerts = {s.id: next((e for e in drive.events if e.fault is s.fault), None)
              for s in SYSTEMS.values()}  # fmt: skip
    systems: dict[str, Any] = {}
    for s in SYSTEMS.values():
        at = fired.get(s.id)
        alert = alerts[s.id]
        systems[s.id] = {
            "name": s.name,
            "alarm_t": at,
            "threshold": alarms[s.id][MAIN_HORIZON].threshold,
            # None once the physics alarm has fired: it is a fact then, not a forecast.
            "risk": {
                str(h): [
                    None if at is not None and m.t >= at else round(model.probability(m.x), 3)
                    for m in rows
                ]
                for h, model in alarms[s.id].items()
            },
            "margin": [round(m.margins[s.id], 3) for m in rows],
            "health": [
                system_health(m.margins[s.id], alert if at is not None and m.t >= at else None)
                for m in rows
            ],
        }
    sensor = next((e for e in drive.events if e.fault is Fault.SENSOR), None)
    systems["sensor"] = {
        "name": "Temperature sensor",
        "alarm_t": sensor.t if sensor else None,
        "threshold": None,
        "risk": {},
        "margin": [],
        "health": [50 if sensor and m.t >= sensor.t else 100 for m in rows],
    }
    return {
        "t": [m.t for m in rows],
        "main_horizon": MAIN_HORIZON,
        "health": [min(s["health"][i] for s in systems.values()) for i in range(len(rows))],
        "systems": systems,
        "motor_forecast_f": {
            str(h): {
                "values": [
                    round(c_to_f(m.motor_c + forecasts[f"temp_{h}"][0].raw(m.x)), 1) for m in rows
                ],
                "p90_error": forecasts[f"temp_{h}"][1],
            }
            for h in HORIZONS
        },
    }


def explain(drive: Drive, t: int, system_id: str, horizon: int) -> dict[str, Any]:
    """Why the model gives this risk, in the driver's units, with what else could explain it."""
    system = SYSTEMS[system_id]
    model = load_models()[0][system_id][horizon]
    rows = [m for m in moments(drive) if m.t <= t]
    alert = next((e for e in drive.events if e.fault is system.fault and e.t <= t), None)
    result: dict[str, Any] = {
        "system": system.id,
        "name": system.name,
        "horizon_s": horizon,
        "confirmed": alert is not None,
        "evidence": alert.detail if alert else None,
        "alternatives": list(system.alternatives),
        "next_step": alert.action if alert else system.next_step,
    }
    if not rows:
        return result | {
            "t": t,
            "risk": None,
            "note": "The first three minutes are used to learn how this truck normally behaves.",
            "contributions": [],
        }
    # After an alarm, explain the last forecast made before it.
    before = [m for m in rows if alert is None or m.t < alert.t] or rows[:1]
    m = before[-1]
    base, phi = model.forest.contributions(m.x)
    order = sorted(range(len(phi)), key=lambda i: -abs(phi[i]))[:6]
    risk = model.probability(m.x)
    return result | {
        "t": m.t,
        "risk": round(risk, 3),
        "typical_risk": round(sigmoid(model.a * base + model.b), 3),
        "warning_level": model.threshold,
        "margin_used": round(m.margins[system_id], 3),
        "observed_when_similar": _observed(system_id, horizon, risk),
        "contributions": [
            {
                "feature": FEATURES[i].id,
                "label": FEATURES[i].label,
                "value": round(m.x[i] * FEATURES[i].scale, 1),
                "unit": FEATURES[i].unit,
                "effect": round(phi[i] * model.a, 3),
            }
            for i in order
        ],
    }


def _observed(system: str, horizon: int, risk: float) -> dict[str, Any] | None:
    """How often the alarm really followed on test drives when the model said about this."""
    bins = model_report()["alarms"][system][str(horizon)]["reliability"]
    if not bins:
        return None
    near: dict[str, Any] = min(bins, key=lambda b: abs(b["predicted"] - risk))
    return near


def at_time(result: dict[str, Any], t: int) -> int | None:
    """Index of the latest insight at or before t."""
    times = [i for i, x in enumerate(result["t"]) if x <= t]
    return times[-1] if times else None
