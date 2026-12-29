"""The list of readings that may be charted, exported, imported or shown to the copilot."""

import csv
import io
import math
from collections.abc import Callable
from dataclasses import dataclass
from typing import Annotated, Any, Literal

from pydantic import BaseModel, Field

from .detectors import c_to_f
from .drive import Drive, Tracker
from .physics import M_PER_MI, MPS_PER_MPH
from .simulator import SCENARIOS, Fault, Reading, Scenario, Truth


def f_to_c(f: float) -> float:
    return (f - 32) * 5 / 9


@dataclass(frozen=True)
class Signal:
    label: str
    unit: str
    read: Callable[[Drive, int], float]


def _at(d: Drive, i: int) -> Reading:
    return d.readings[i]


SIGNALS: dict[str, Signal] = {
    "speed": Signal("Speed", "mph", lambda d, i: d.readings[i].speed_mps / MPS_PER_MPH),
    "power": Signal("Power", "kW", lambda d, i: d.readings[i].power_w / 1000),
    "current": Signal("Battery current", "A", lambda d, i: d.readings[i].current_a),
    "voltage": Signal("Battery voltage", "V", lambda d, i: d.readings[i].voltage_v),
    "charge": Signal("Charge", "%", lambda d, i: d.readings[i].soc * 100),
    "range": Signal("Estimated range", "mi", lambda d, i: d.range_mi[i]),
    "motor_temp": Signal("Motor temperature", "°F", lambda d, i: c_to_f(_at(d, i).motor_temp_c)),
    "motor_expected": Signal(
        "Expected motor temperature", "°F", lambda d, i: c_to_f(d.expected_motor_c[i])
    ),
    "pack_temp": Signal("Battery temperature", "°F", lambda d, i: c_to_f(_at(d, i).pack_temp_c)),
    "outside_temp": Signal("Outside temperature", "°F", lambda d, i: c_to_f(_at(d, i).outside_c)),
    "grade": Signal("Road grade", "%", lambda d, i: d.readings[i].grade * 100),
    "tire_fl": Signal("Front left tire", "psi", lambda d, i: d.readings[i].tires_psi[0]),
    "tire_fr": Signal("Front right tire", "psi", lambda d, i: d.readings[i].tires_psi[1]),
    "tire_rl": Signal("Rear left tire", "psi", lambda d, i: d.readings[i].tires_psi[2]),
    "tire_rr": Signal("Rear right tire", "psi", lambda d, i: d.readings[i].tires_psi[3]),
}  # fmt: skip
SignalId = Literal[
    "speed", "power", "current", "voltage", "charge", "range", "motor_temp", "motor_expected",
    "pack_temp", "outside_temp", "grade", "tire_fl", "tire_fr", "tire_rl", "tire_rr",
]  # fmt: skip


def series(drive: Drive, signal: str, start: int, end: int, step: int = 1) -> list[float]:
    read = SIGNALS[signal].read
    return [round(read(drive, i), 2) for i in range(start, end + 1, step)]


def energy_use(drive: Drive, end: int | None = None) -> float:
    """Watt-hours per mile since the start of the drive."""
    rows = drive.readings[: None if end is None else end + 1]
    miles = sum(r.speed_mps for r in rows) / M_PER_MI
    return sum(r.power_w for r in rows) / 3600 / max(miles, 0.01)


# --- Charts -----------------------------------------------------------------------------


class ChartSpec(BaseModel):
    """The only thing a person or the AI can ask for. Nothing in it is ever executed."""

    kind: Literal["line", "scatter", "histogram", "correlation", "compare_drives"]
    signals: Annotated[list[SignalId], Field(max_length=6)] = Field(default_factory=list)
    last_minutes: float | None = Field(None, gt=0, le=60)
    drives: Annotated[list[str], Field(max_length=6)] = Field(default_factory=list)


class ChartError(ValueError):
    """The spec is well formed but cannot be drawn. The message is safe to show."""


def correlation(a: list[float], b: list[float]) -> float | None:
    n = len(a)
    ma, mb = sum(a) / n, sum(b) / n
    va, vb = sum((x - ma) ** 2 for x in a), sum((y - mb) ** 2 for y in b)
    if va < 1e-9 or vb < 1e-9:
        return None  # a constant has no correlation with anything
    return round(
        sum((x - ma) * (y - mb) for x, y in zip(a, b, strict=True)) / math.sqrt(va * vb), 2
    )


def build_chart(
    spec: ChartSpec, drive: Drive, t: int, load: Callable[[str, int], Drive]
) -> dict[str, Any]:
    """Chart data from recorded readings up to time t."""
    signals = list(dict.fromkeys(spec.signals))
    start = max(0, t - round(spec.last_minutes * 60)) if spec.last_minutes else 0
    if t - start < 10 and spec.kind != "compare_drives":
        raise ChartError("There is not enough data yet. Let the drive play a little longer.")
    names = {s: {"label": SIGNALS[s].label, "unit": SIGNALS[s].unit} for s in signals}
    out: dict[str, Any] = {"kind": spec.kind, "signals": names, "from_s": start, "to_s": t}

    if spec.kind == "compare_drives":
        drives = [d for d in dict.fromkeys(spec.drives) if d in SCENARIOS]
        if len(drives) < 2:
            raise ChartError("Choose at least two drives to compare.")
        loaded = [load(d, SCENARIOS[d].demo_seed) for d in drives]
        if signals:
            s = signals[0]
            averages = [sum(v) / len(v) for d in loaded if (v := series(d, s, 0, 719))]
            title, unit = f"Average {SIGNALS[s].label.lower()}", SIGNALS[s].unit
        else:
            averages = [energy_use(d) for d in loaded]
            title, unit = "Energy use", "Wh/mi"
        return out | {
            "title": f"{title} by drive", "unit": unit,
            "bars": [{"label": d.scenario.name, "value": round(v, 1)}
                     for d, v in zip(loaded, averages, strict=True)],
        }  # fmt: skip

    need = {"line": 1, "scatter": 2, "histogram": 1, "correlation": 2}[spec.kind]
    if len(signals) < need:
        raise ChartError(f"Choose at least {need} reading{'s' if need > 1 else ''} for this chart.")
    step = max(1, (t - start) // 360)
    labels = [SIGNALS[s].label for s in signals]
    if spec.kind == "line":
        return out | {
            "title": ", ".join(labels),
            "x": list(range(start, t + 1, step)),
            "series": {s: series(drive, s, start, t, step) for s in signals},
            "events": [{"t": e.t, "title": e.title, "severity": e.severity}
                       for e in drive.events if start <= e.t <= t],
        }  # fmt: skip
    if spec.kind == "scatter":
        a, b = (series(drive, s, start, t, step) for s in signals[:2])
        return out | {
            "title": f"{labels[1]} against {labels[0].lower()}",
            "points": [list(p) for p in zip(a, b, strict=True)],
            "correlation": correlation(a, b),
        }
    if spec.kind == "histogram":
        found = series(drive, signals[0], start, t)
        lo, hi = min(found), max(found)
        width = max((hi - lo) / 12, 1e-6)
        counts = [0] * 12
        for x in found:
            counts[min(11, int((x - lo) / width))] += 1
        return out | {
            "title": f"How often: {labels[0].lower()}", "low": round(lo, 2),
            "bin_width": round(width, 4), "counts": counts,
        }  # fmt: skip
    data = {s: series(drive, s, start, t, step) for s in signals}
    return out | {
        "title": "Correlation between readings",
        "matrix": [[correlation(data[a], data[b]) for b in signals] for a in signals],
    }


# --- CSV --------------------------------------------------------------------------------

COLUMNS = (
    "t", "speed_mph", "grade_pct", "outside_f", "power_kw", "current_a", "voltage_v",
    "charge_pct", "motor_f", "battery_f", "tire_fl", "tire_fr", "tire_rl", "tire_rr",
)  # fmt: skip
LIMITS = {
    "speed_mph": (0, 150), "grade_pct": (-40, 40), "outside_f": (-80, 160),
    "power_kw": (-400, 900), "current_a": (-1500, 3000), "voltage_v": (100, 1000),
    "charge_pct": (0, 100), "motor_f": (-80, 700), "battery_f": (-80, 300),
    "tire_fl": (0, 120), "tire_fr": (0, 120), "tire_rl": (0, 120), "tire_rr": (0, 120),
}  # fmt: skip
MAX_ROWS, MIN_ROWS = 3600, 240


class TelemetryFileError(ValueError):
    """Something is wrong with an uploaded file. The message says what and where."""


def to_csv(drive: Drive) -> str:
    out = io.StringIO()
    w = csv.writer(out, lineterminator="\n")
    w.writerow(COLUMNS)
    for r in drive.readings:
        w.writerow([
            r.t, round(r.speed_mps / MPS_PER_MPH, 4), round(r.grade * 100, 4),
            round(c_to_f(r.outside_c), 3), round(r.power_w / 1000, 4), round(r.current_a, 3),
            round(r.voltage_v, 3), round(r.soc * 100, 5), round(c_to_f(r.motor_temp_c), 3),
            round(c_to_f(r.pack_temp_c), 3), *(round(p, 3) for p in r.tires_psi),
        ])  # fmt: skip
    return out.getvalue()


UPLOADED = Scenario("upload", "Uploaded drive", "Readings from a file you chose.", Fault.NONE)


def from_csv(text: str) -> Drive:
    """Runs the detectors over someone's own recording, one reading per second."""
    reader = csv.DictReader(io.StringIO(text.lstrip("\ufeff")))
    missing = [c for c in COLUMNS if c not in (reader.fieldnames or [])]
    if missing:
        raise TelemetryFileError(f"The file is missing these columns: {', '.join(missing)}.")
    readings: list[Reading] = []
    speed = None
    for i, row in enumerate(reader):
        if i >= MAX_ROWS:
            raise TelemetryFileError(f"The file has more than {MAX_ROWS:,} rows (one hour).")
        v: dict[str, float] = {}
        for c, (lo, hi) in LIMITS.items():
            try:
                v[c] = float(row[c])
            except (TypeError, ValueError):
                raise TelemetryFileError(f"Row {i + 2}: {c} is not a number.") from None
            if not lo <= v[c] <= hi:
                raise TelemetryFileError(f"Row {i + 2}: {c} should be between {lo} and {hi}.")
        now = v["speed_mph"] * MPS_PER_MPH
        readings.append(Reading(
            t=i, speed_mps=now, accel_mps2=now - (now if speed is None else speed),
            grade=v["grade_pct"] / 100, outside_c=f_to_c(v["outside_f"]),
            power_w=v["power_kw"] * 1000, current_a=v["current_a"], voltage_v=v["voltage_v"],
            soc=v["charge_pct"] / 100, motor_temp_c=f_to_c(v["motor_f"]),
            pack_temp_c=f_to_c(v["battery_f"]),
            tires_psi=(v["tire_fl"], v["tire_fr"], v["tire_rl"], v["tire_rr"]),
        ))  # fmt: skip
        speed = now
    if len(readings) < MIN_ROWS:
        raise TelemetryFileError(
            f"The file has {len(readings)} rows. The detectors need at least {MIN_ROWS} seconds."
        )
    tracker = Tracker()
    drive = Drive(UPLOADED, 0, Truth(Fault.NONE, None), readings, [], [], [])
    for r in readings:
        drive.events.extend(tracker.update(r))
        drive.expected_motor_c.append(tracker.expected_motor_c)
        drive.range_mi.append(tracker.range_mi)
    return drive
