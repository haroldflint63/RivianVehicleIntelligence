"""Runs the model that predicts losing cellular within the next 60 seconds.

Trained by ml/train_outage.py on simulated roads. Satellite visibility needs no model: the orbit
says when a satellite will set, so that part is calculated.
"""

import json
from functools import lru_cache
from pathlib import Path
from typing import Any

from .network import SIGNAL_FEATURES
from .trees import Forest, sigmoid

DATA = Path(__file__).resolve().parents[1] / "data"
MODEL_FILE = DATA / "outage_model.json"
REPORT_FILE = DATA / "outage_report.json"


@lru_cache(maxsize=1)
def _model() -> tuple[Forest, float, float]:
    raw = json.loads(MODEL_FILE.read_text())
    if raw["features"] != [f[0] for f in SIGNAL_FEATURES]:
        raise RuntimeError("outage_model.json used different features. Run ml/train_outage.py.")
    return Forest.load(raw), raw["a"], raw["b"]


def cellular_risk(x: list[float]) -> float:
    """Chance that every cellular network is gone within 60 seconds."""
    forest, a, b = _model()
    return sigmoid(a * forest.raw(x) + b)


@lru_cache(maxsize=1)
def outage_report() -> dict[str, Any]:
    report: dict[str, Any] = json.loads(REPORT_FILE.read_text())
    return report
