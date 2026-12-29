"""Trains and tests the model that predicts losing cellular within 60 seconds.

    python ml/train_outage.py

Training, calibration and test roads use different random seeds, and whole roads stay on one side
of a split. One kind of road, the canyon, is never trained on, to see what happens somewhere new.
Everything is simulated, so the scores say how well the model learned this simulator and nothing
about a real network.
"""

import json
import random
import sys
from collections.abc import Callable
from itertools import pairwise
from pathlib import Path
from typing import Any

import numpy as np
from sklearn.linear_model import LogisticRegression
from sklearn.metrics import brier_score_loss
from sklearn.pipeline import make_pipeline
from sklearn.preprocessing import StandardScaler

sys.path.insert(0, str(Path(__file__).resolve().parent))
from train import ROOT, boosted, export, row_metrics

from vehicle_intel.network import (
    NO_SKY,
    SIGNAL_FEATURES,
    USABLE,
    NetworkFault,
    SignalHistory,
    Zone,
    cellular_signals,
    fault_factor,
    link_samples,
    registered,
    straight_line_seconds,
)

HORIZON, SECONDS, STEP, SUSTAIN = 60, 900, 3, 3
SPLITS = {"train": (0, 260), "calibration": (10_000, 90), "test": (20_000, 160)}
ROADS = ("city", "highway", "mountain")
IN_APP = 0.5
FALSE_PER_HOUR = 2.0  # each one only powers up a satellite terminal, so some are acceptable


def random_road(kind: str, rng: random.Random) -> tuple[list[Zone], list[NetworkFault]]:
    zones, total = [], 0
    while total < SECONDS:
        roll = rng.random()
        if kind == "city":
            seconds = rng.randint(40, 160)
            lte = rng.uniform(0.7, 0.95) if roll < 0.7 else rng.uniform(0.25, 0.6)
            nr = lte * rng.uniform(0.6, 1.0)
        elif kind == "highway":
            seconds = rng.randint(60, 240)
            lte = 0.0 if roll < 0.15 else rng.uniform(0.25, 0.9)
            nr = lte * rng.uniform(0.0, 0.8)
        elif kind == "mountain":
            seconds = rng.randint(50, 220)
            lte = rng.uniform(0.0, 0.1) if roll < 0.4 else rng.uniform(0.2, 0.8)
            nr = lte * rng.uniform(0.0, 0.4)
        else:  # canyon: short, sharp changes that the training roads do not have
            seconds = rng.randint(20, 80)
            lte = 0.0 if roll < 0.35 else rng.uniform(0.3, 0.7)
            nr = 0.0
        zones.append(Zone(seconds, nr, lte))
        total += seconds
    faults = []
    if rng.random() < 0.35:  # an outage that the road itself does not announce
        faults.append(NetworkFault("cellular_outage", rng.randint(120, 780), rng.randint(40, 200)))
    return zones, faults


def drive_road(kind: str, seed: int) -> dict[str, Any]:
    rng = random.Random(f"road:{kind}:{seed}")
    zones, faults = random_road(kind, rng)
    nr, lte = cellular_signals(zones, SECONDS, rng)
    history, rows, up = SignalHistory(), [], []
    fade = [min((fault_factor(f, t) for f in faults), default=1.0) for t in range(SECONDS)]
    nr, lte = (registered([s * k for s, k in zip(v, fade, strict=True)]) for v in (nr, lte))
    for t in range(SECONDS):
        s = link_samples(t, nr[t], lte[t], 0.0, NO_SKY, 0.0, [], rng)
        x = history.update(s)
        up.append(s["5g"].up or s["lte"].up)
        if x is not None and t >= 30 and t % STEP == 0:
            rows.append((t, x))
    # An outage starts when there is no signal for a few seconds in a row.
    starts = [
        t for t in range(1, SECONDS - SUSTAIN)
        if up[t - 1] and not any(up[t : t + SUSTAIN])
    ]  # fmt: skip
    keep = [(t, x) for t, x in rows if t + HORIZON < SECONDS]
    labels = [any(t < s <= t + HORIZON for s in starts) for t, _ in keep]
    return {
        "rows": [x for _, x in keep], "times": [t for t, _ in keep], "y": labels,
        # A signal that flickers at the edge is one outage, not several.
        "starts": [s for s in starts if 60 <= s < SECONDS - HORIZON and all(up[s - 20 : s])],
        "any_start": starts,
    }  # fmt: skip


def per_event(roads: list[dict[str, Any]], scores: list[Any], threshold: float) -> dict[str, Any]:
    """What a driver would notice: was each outage announced, how early, and how often for
    nothing. A warning lasts until the score has been below the threshold for 30 seconds."""
    found, leads, false, total = 0, [], 0, 0
    for road, s in zip(roads, scores, strict=True):
        warnings: list[int] = []
        last = -999
        for t, p in zip(road["times"], s, strict=True):
            if p >= threshold:
                if t - last > 30:
                    warnings.append(t)
                last = t
        total += len(road["starts"])
        for start in road["starts"]:
            # Counted from when the warning went up, at most two minutes before.
            early = [w for w in warnings if start - 120 <= w < start]
            if early:
                found += 1
                leads.append(start - early[0])
        false += sum(not any(w < s0 <= w + 120 for s0 in road["any_start"]) for w in warnings)
    hours = len(roads) * (SECONDS - 30 - HORIZON) / 3600
    return {
        "outages": total,
        "outages_announced": found,
        "false_warnings_per_hour": round(false / hours, 2),
        "median_lead_s": float(np.median(leads)) if leads else None,
    }


def split(roads: list[dict[str, Any]], score: Callable[[Any], Any]) -> list[Any]:
    return [score(np.array(r["rows"])) if r["rows"] else np.array([]) for r in roads]


def main() -> None:
    data = {
        name: [drive_road(kind, seed) for kind in ROADS for seed in range(first, first + n)]
        for name, (first, n) in SPLITS.items()
    }
    data["canyon"] = [drive_road("canyon", seed) for seed in range(30_000, 30_160)]
    x = {k: np.array([r for road in v for r in road["rows"]]) for k, v in data.items()}
    y = {k: np.array([r for road in v for r in road["y"]], dtype=int) for k, v in data.items()}

    tree = boosted(True).fit(x["train"], y["train"])
    margin = lambda v: tree.predict(v, output_margin=True)  # noqa: E731
    platt = LogisticRegression().fit(
        margin(x["calibration"]).reshape(-1, 1), y["calibration"]
    )  # fmt: skip
    a, b = float(platt.coef_[0][0]), float(platt.intercept_[0])
    linear = make_pipeline(StandardScaler(), LogisticRegression(max_iter=2000))
    linear.fit(x["train"], y["train"])
    contenders: dict[str, Callable[[Any], Any]] = {
        "Signal is weak": lambda v: USABLE / np.maximum(v[:, 0], 0.01),
        "Straight-line trend": lambda v: np.array(
            [HORIZON / max(1.0, straight_line_seconds(list(r))) for r in v]
        ),
        "Logistic regression": lambda v: linear.predict_proba(v)[:, 1],
        "XGBoost": lambda v: 1 / (1 + np.exp(-(a * margin(v) + b))),
    }

    report: dict[str, Any] = {
        "horizon_s": HORIZON,
        "roads": {k: len(v) for k, v in data.items()},
        "road_seconds": SECONDS,
        "rows": {k: len(v) for k, v in y.items()},
        "positive_share": {k: round(float(v.mean()), 4) for k, v in y.items()},
        "false_warning_budget_per_hour": FALSE_PER_HOUR,
        "models": {},
        "unseen_road": {},
    }
    for name, score in contenders.items():
        values = score(x["calibration"])
        by_road = split(data["calibration"], score)
        # The most sensitive setting that keeps false warnings within budget.
        threshold = float(np.max(values))
        for q in np.unique(np.quantile(values, np.linspace(0.4, 0.999, 120))):
            got = per_event(data["calibration"], by_road, float(q))
            if got["false_warnings_per_hour"] <= FALSE_PER_HOUR:
                threshold = float(q)
                break
        for where, key in (("test", "models"), ("canyon", "unseen_road")):
            s = score(x[where])
            report[key][name] = {
                "threshold": round(threshold, 4),
                **row_metrics(y[where], s, threshold),
                **per_event(data[where], split(data[where], score), threshold),
            }
            if name in ("Logistic regression", "XGBoost"):
                report[key][name]["brier"] = round(brier_score_loss(y[where], s), 4)
    p = contenders["XGBoost"](x["test"])
    report["in_app"] = {
        "threshold": IN_APP,
        **row_metrics(y["test"], p, IN_APP),
        **per_event(data["test"], split(data["test"], contenders["XGBoost"]), IN_APP),
    }
    edges = np.array([0, 0.05, 0.15, 0.3, 0.5, 0.7, 0.9, 1.0001])
    report["reliability"] = [
        {
            "predicted": round(float(p[m].mean()), 3),
            "observed": round(float(y["test"][m].mean()), 3),
            "n": int(m.sum()),
        }
        for lo, hi in pairwise(edges)
        if (m := (p >= lo) & (p < hi)).sum() >= 20
    ]
    exported = export(tree, x["test"])
    import xgboost as xgb

    shap = tree.get_booster().predict(xgb.DMatrix(x["test"][::10]), pred_contribs=True)
    gain = np.abs(shap[:, :-1]).mean(axis=0)
    report["importance"] = {
        SIGNAL_FEATURES[i][1]: round(float(gain[i]), 3) for i in np.argsort(-gain)
    }
    folder = ROOT / "data"
    model = {"features": [f[0] for f in SIGNAL_FEATURES], **exported, "a": a, "b": b}
    (folder / "outage_model.json").write_text(json.dumps(model, separators=(",", ":")))
    (folder / "outage_report.json").write_text(json.dumps(report, indent=1) + "\n")
    print(json.dumps({k: report[k] for k in ("models", "unseen_road", "in_app")}, indent=1))


if __name__ == "__main__":
    main()
