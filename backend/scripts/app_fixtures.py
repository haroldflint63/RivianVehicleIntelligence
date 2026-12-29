"""Writes real API answers for the app's tests, so both sides agree on the format.

Run from backend/ after changing a response: python scripts/app_fixtures.py
tests/test_api.py fails if these files are out of date.
"""

import json
from pathlib import Path
from typing import Any

from fastapi.testclient import TestClient

from vehicle_intel.app import app
from vehicle_intel.mission import EPOCH
from vehicle_intel.satellites import (
    Observer,
    ground_point,
    position,
    snapshot,
    speed_km_s,
)

FOLDER = Path(__file__).parents[2] / "flutter_app/test/fixtures"
DRIVE = "/api/drives/cooling_failure/51"


def orbits() -> dict[str, Any]:
    """Positions the browser's own orbit code has to reproduce. See twin/orbits.test.mjs."""
    here, start = Observer(34.05, -118.24), EPOCH
    rows = []
    for k, sat in enumerate(snapshot()[::9]):
        t = start + k * 977
        p = position(sat, t)
        assert p
        look = here.look(p)
        rows.append(
            {
                "id": sat.norad_id, "time": t, "position": [round(x, 3) for x in p],
                "elevation": round(look.elevation, 4), "range": round(look.range_km, 3),
                "altitude": round(ground_point(p)[2], 3), "speed": round(speed_km_s(sat, t), 5),
            }
        )  # fmt: skip
    return {
        "lat": here.lat, "lon": here.lon, "count": len(snapshot()),
        "operating": sum(s.at_operating_altitude for s in snapshot()), "satellites": rows,
    }  # fmt: skip


def answers() -> dict[str, Any]:
    with TestClient(app) as client:
        chart = {
            "spec": {"kind": "scatter", "signals": ["speed", "motor_temp"]},
            "scenario": "cooling_failure",
            "seed": 51,
            "t": 300,
        }
        return {
            "drive": client.get(DRIVE).json(),
            "explain": client.get(f"{DRIVE}/explain?system=cooling&t=400&horizon=60").json(),
            "chart": client.post("/api/chart", json=chart).json(),
            "models": client.get("/api/models").json(),
            "benchmark": client.get("/api/benchmark").json(),
            "missions": client.get("/api/missions").json(),
            "mission": client.get("/api/missions/demo/74").json(),
            "fleet_network": client.get("/api/fleet/network?event=broker").json(),
            "connectivity": client.get("/api/connectivity/report").json(),
            "orbits": orbits(),
        }


if __name__ == "__main__":
    FOLDER.mkdir(parents=True, exist_ok=True)
    for name, body in answers().items():
        (FOLDER / f"{name}.json").write_text(json.dumps(body, separators=(",", ":")) + "\n")
