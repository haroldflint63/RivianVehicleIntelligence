"""Scores the detectors on labelled simulated drives.

Thresholds were tuned on seeds below 1000. This script reports on seeds from 5000 up,
which tuning never touched. Run from backend/:  python scripts/benchmark.py
"""

import argparse
import json
import os
import statistics
import sys
from collections.abc import Callable
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from vehicle_intel.detectors import (
    Detector,
    MotorThermalMonitor,
    PackResistanceMonitor,
    TirePressureMonitor,
    ZScoreBaseline,
)
from vehicle_intel.simulator import SCENARIOS as ALL_SCENARIOS
from vehicle_intel.simulator import Fault, ground_truth, simulate

SCENARIOS = {k: s for k, s in ALL_SCENARIOS.items() if s.scored}

DURATION = 720
SYSTEMS: dict[str, Callable[[], list[Detector]]] = {
    "baseline": lambda: [ZScoreBaseline()],
    "physics": lambda: [MotorThermalMonitor(), TirePressureMonitor(), PackResistanceMonitor()],
}


# (slack in C, alarm in degree-seconds) settings compared on the tuning seeds
OPERATING_POINTS = [(3.0, 150.0), (4.0, 200.0), (5.0, 250.0), (6.0, 300.0)]


def sweep_one(job: tuple[str, int]) -> list[tuple[bool, int]]:
    """For each setting: was a cooling fault identified, and how many false alarms."""
    scenario_id, seed = job
    truth = ground_truth(SCENARIOS[scenario_id], seed)
    monitors = [MotorThermalMonitor(slack_c=s, alarm=a) for s, a in OPERATING_POINTS]
    found: list[list[int]] = [[] for _ in monitors]
    for r in simulate(SCENARIOS[scenario_id], seed, DURATION):
        for i, m in enumerate(monitors):
            if (e := m.update(r)) and e.fault is Fault.COOLING:
                found[i].append(e.t)
    onset = truth.onset_s if truth.fault is Fault.COOLING else None
    hits = [[t for t in f if onset is not None and t >= onset] for f in found]
    return [(bool(h), len(f) - len(h)) for h, f in zip(hits, found, strict=True)]


def run_one(job: tuple[str, int]) -> list[dict[str, object]]:
    scenario_id, seed = job
    truth = ground_truth(SCENARIOS[scenario_id], seed)
    systems = {name: make() for name, make in SYSTEMS.items()}
    claims: dict[str, list[tuple[int, Fault]]] = {name: [] for name in systems}
    for r in simulate(SCENARIOS[scenario_id], seed, DURATION):
        for name, detectors in systems.items():
            claims[name] += [(e.t, e.fault) for d in detectors if (e := d.update(r))]
    rows: list[dict[str, object]] = []
    for name, found in claims.items():
        onset = truth.onset_s
        right = [t for t, f in found if onset is not None and t >= onset and f is truth.fault]
        rows.append(
            {
                "system": name,
                "scenario": scenario_id,
                "faulty": onset is not None,
                "identified": bool(right),
                "delay": right[0] - onset if right and onset is not None else None,
                # Any claim that is early or names the wrong fault is a false alarm.
                "false_alarms": len(found) - len(right),
            }
        )
    return rows


def summarise(rows: list[dict[str, object]], seeds: int) -> dict[str, object]:
    out: dict[str, object] = {}
    for system in SYSTEMS:
        mine = [r for r in rows if r["system"] == system]
        faulty = [r for r in mine if r["faulty"]]
        delays = [int(str(r["delay"])) for r in faulty if r["delay"] is not None]
        per = {}
        for sid, sc in SCENARIOS.items():
            sub = [r for r in mine if r["scenario"] == sid]
            ds = [int(str(r["delay"])) for r in sub if r["delay"] is not None]
            per[sid] = {
                "name": sc.name,
                "faulty": sc.fault is not Fault.NONE,
                "drives": len(sub),
                "identified": sum(bool(r["identified"]) for r in sub),
                "drives_with_false_alarm": sum(int(str(r["false_alarms"])) > 0 for r in sub),
                "median_delay_s": statistics.median(ds) if ds else None,
            }
        hours = len(mine) * DURATION / 3600
        out[system] = {
            "faults": len(faulty),
            "identified": sum(bool(r["identified"]) for r in faulty),
            "false_alarms_per_hour": round(
                sum(int(str(r["false_alarms"])) for r in mine) / hours, 2
            ),
            "median_delay_s": statistics.median(delays) if delays else None,
            "scenarios": per,
        }
    return {"seeds_per_scenario": seeds, "drive_seconds": DURATION, "systems": out}


def main() -> None:
    p = argparse.ArgumentParser()
    p.add_argument("--seeds", type=int, default=100)
    p.add_argument("--first-seed", type=int, default=5000)
    p.add_argument("--out", type=Path)
    a = p.parse_args()
    jobs = [(s, seed) for s in SCENARIOS for seed in range(a.first_seed, a.first_seed + a.seeds)]
    with ProcessPoolExecutor(max_workers=max(1, (os.cpu_count() or 2) - 2)) as pool:
        rows = [row for part in pool.map(run_one, jobs, chunksize=8) for row in part]
        tuning = [(s, seed) for s in SCENARIOS for seed in range(a.seeds)]
        swept = list(pool.map(sweep_one, tuning, chunksize=8))
    result = summarise(rows, a.seeds)
    hours = len(tuning) * DURATION / 3600
    result["cooling_operating_points"] = [
        {
            "slack_c": slack,
            "alarm": alarm,
            "faults": a.seeds,
            "identified": sum(run[i][0] for run in swept),
            "false_alarms_per_hour": round(sum(run[i][1] for run in swept) / hours, 3),
        }
        for i, (slack, alarm) in enumerate(OPERATING_POINTS)
    ]
    text = json.dumps(result, indent=2)
    if a.out:
        a.out.write_text(text + "\n")
    print(text)


if __name__ == "__main__":
    main()
