"""Writes real API answers for the app's tests, so both sides agree on the format.

Run from backend/ after changing a response: python scripts/app_fixtures.py
tests/test_api.py fails if these files are out of date.
"""

import json
from pathlib import Path
from typing import Any

from fastapi.testclient import TestClient

from vehicle_intel.app import app

FOLDER = Path(__file__).parents[2] / "flutter_app/test/fixtures"
DRIVE = "/api/drives/cooling_failure/51"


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
        }


if __name__ == "__main__":
    FOLDER.mkdir(parents=True, exist_ok=True)
    for name, body in answers().items():
        (FOLDER / f"{name}.json").write_text(json.dumps(body, separators=(",", ":")) + "\n")
