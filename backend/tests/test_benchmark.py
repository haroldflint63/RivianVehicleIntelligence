"""Fails the build if a change makes detection worse."""

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))

from benchmark import run_one, summarise

from vehicle_intel.simulator import SCENARIOS

SEEDS = 25


def test_detection_quality_does_not_regress():
    rows = [r for s in SCENARIOS for seed in range(9000, 9000 + SEEDS) for r in run_one((s, seed))]
    systems = summarise(rows, SEEDS)["systems"]
    ours, baseline = systems["physics"], systems["baseline"]
    assert ours["identified"] / ours["faults"] >= 0.80
    assert ours["false_alarms_per_hour"] <= 0.15
    assert baseline["false_alarms_per_hour"] > 50 * ours["false_alarms_per_hour"]
