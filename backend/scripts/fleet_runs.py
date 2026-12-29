"""Works out what the Network Operations page shows: twelve trucks through four kinds of day.

Run after changing the network, delivery or mission code:  python scripts/fleet_runs.py
"""

import json
import sys
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from vehicle_intel.mission import FLEET_EVENTS, FLEET_RUNS, run_fleet


def main() -> None:
    with ProcessPoolExecutor() as pool:
        runs = dict(zip(FLEET_EVENTS, pool.map(run_fleet, FLEET_EVENTS), strict=True))
    FLEET_RUNS.write_text(json.dumps(runs, separators=(",", ":")) + "\n")
    print(f"{FLEET_RUNS.name}: {FLEET_RUNS.stat().st_size // 1024} KB")


if __name__ == "__main__":
    main()
