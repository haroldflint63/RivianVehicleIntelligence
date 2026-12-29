"""Compares ways of managing the connection over many simulated drives.

    python scripts/network_benchmark.py

One good-looking run proves nothing, so this plays every mission with many seeds and writes the
averages to data/network_report.json. Every number in it is simulated.
"""

import json
import os
import sys
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path
from statistics import mean, median
from typing import Any

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from vehicle_intel.mission import (  # noqa: E402
    MISSIONS,
    build_world,
    policies,
    run_network,
    summarise,
)
from vehicle_intel.network import Policy  # noqa: E402

SEEDS = range(500, 540)
KEYS = ("offline_s", "outages", "switches", "switches_without_a_gap", "average_watts",
        "critical_longest_wait_s", "delivered_share", "dropped")  # fmt: skip


def one(job: tuple[str, int]) -> dict[str, dict[str, Any]]:
    world = build_world(MISSIONS[job[0]], job[1])
    return {k: summarise(run_network(world, p)) for k, (_, p) in policies(Policy()).items()}


def main() -> None:
    jobs = [(m, s) for m in MISSIONS for s in SEEDS]
    with ProcessPoolExecutor(max_workers=max(1, (os.cpu_count() or 2) - 2)) as pool:
        runs = list(pool.map(one, jobs, chunksize=8))
    rows = []
    for k, (name, _) in policies(Policy()).items():
        got = [r[k] for r in runs]
        recovery = [r["recovery_s"] for r in got if r["recovery_s"] is not None]
        rows.append(
            {
                "id": k,
                "name": name,
                **{key: round(mean(r[key] for r in got), 4) for key in KEYS},
                "drives_never_offline": sum(r["offline_s"] == 0 for r in got),
                "median_recovery_s": median(recovery) if recovery else None,
            }
        )
    better = sum(r["predictive"]["offline_s"] < r["scored"]["offline_s"] for r in runs)
    worse = sum(r["predictive"]["offline_s"] > r["scored"]["offline_s"] for r in runs)
    out = {
        "drives": len(jobs),
        "missions": len(MISSIONS),
        "seeds": [SEEDS.start, SEEDS.stop - 1],
        "policies": rows,
        "prediction_helped": better,
        "prediction_hurt": worse,
    }
    (ROOT / "data" / "network_report.json").write_text(json.dumps(out, indent=1) + "\n")
    print(json.dumps(out, indent=1))


if __name__ == "__main__":
    main()
