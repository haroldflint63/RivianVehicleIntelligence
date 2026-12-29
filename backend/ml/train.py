"""Trains the early-warning models and writes everything the app needs to run them.

    pip install -e ".[ml]" && python ml/train.py

What is predicted: the chance that a physics alarm will fire within the next 30, 60 or 120
seconds. The physics detectors stay in charge; this only says whether one looks likely soon.
Labels come from when the alarm actually fired later in the same drive.

Leakage rules:
- Whole drives are split, never rows. Each seed is a different truck (drag, cooling, losses,
  battery resistance and tire offsets all vary), so no truck is in two splits.
- Inputs come from vehicle_intel.features, which only sees past sensor readings.
- Thresholds and calibration are fitted on the calibration drives. Test drives are scored once.
"""

import json
import os
import sys
import time
import warnings
from collections.abc import Callable
from concurrent.futures import ProcessPoolExecutor
from itertools import pairwise
from pathlib import Path
from typing import Any

import numpy as np
import xgboost as xgb
from sklearn.ensemble import IsolationForest
from sklearn.linear_model import LogisticRegression
from sklearn.metrics import (
    average_precision_score,
    brier_score_loss,
    confusion_matrix,
    precision_recall_fscore_support,
    roc_auc_score,
)
from sklearn.pipeline import make_pipeline
from sklearn.preprocessing import StandardScaler

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
warnings.filterwarnings("ignore", category=RuntimeWarning)  # spurious BLAS warnings on macOS

from vehicle_intel.drive import Tracker  # noqa: E402
from vehicle_intel.features import FEATURE_IDS, READY_S, FeatureTracker  # noqa: E402
from vehicle_intel.simulator import SCENARIOS, Fault, ground_truth, simulate  # noqa: E402
from vehicle_intel.trees import Forest, sigmoid  # noqa: E402

DURATION, STEP = 720, 5
HORIZONS = (30, 60, 120)
SYSTEMS = {"cooling": Fault.COOLING, "tire": Fault.TIRE, "battery": Fault.BATTERY}
SPLITS = {"train": (20_000, 160), "calibration": (30_000, 80), "test": (40_000, 100)}
MAX_FALSE_PER_HOUR = 0.10
IN_APP = 0.5
MARGIN = {  # (current value, trend per minute, alarm level) for the straight-line baseline
    "cooling": ("motor_margin", None),
    "tire": ("tire_drop", "tire_trend"),
    "battery": ("pack_ratio", "pack_ratio_trend"),
}
COL = {f: i for i, f in enumerate(FEATURE_IDS)}


def one_drive(job: tuple[str, int]) -> dict[str, Any]:
    scenario, seed = job
    tracker, features = Tracker(), FeatureTracker()
    rows, times, alarms = [], [], {}
    temp, power, expected = [], [], []
    for r in simulate(SCENARIOS[scenario], seed, DURATION):
        for e in tracker.update(r):
            alarms.setdefault(e.fault.value, r.t)
        features.update(r, tracker)
        temp.append(tracker.thermal.accepted_c)
        power.append(r.power_w / 1000)
        expected.append(tracker.expected_motor_c)
        if r.t >= READY_S and r.t % STEP == 0:
            rows.append(features.vector())
            times.append(r.t)
    truth = ground_truth(SCENARIOS[scenario], seed)
    real = {truth.fault.value} | {SCENARIOS[scenario].second.value}
    return {
        "scenario": scenario, "rows": rows, "times": times, "alarms": alarms,
        "real": real, "onset": truth.onset_s, "temp": temp, "power": power,
    }  # fmt: skip


def table(drives: list[dict[str, Any]], fault: Fault, horizon: int) -> tuple[Any, Any, Any]:
    """Rows before the alarm whose outcome is known, their labels, and which drive each is from."""
    x, y, g = [], [], []
    for k, d in enumerate(drives):
        alarm = d["alarms"].get(fault.value)
        for t, row in zip(d["times"], d["rows"], strict=True):
            if alarm is not None and t >= alarm:
                break
            if t + horizon >= DURATION and alarm is None:
                break  # the drive ends before we would know
            x.append(row)
            y.append(alarm is not None and alarm <= t + horizon)
            g.append(k)
    return np.array(x), np.array(y, dtype=int), np.array(g)


def boosted(classify: bool, positives: float = 0.5) -> Any:
    common = {
        "n_estimators": 90, "max_depth": 3, "learning_rate": 0.1, "subsample": 0.8,
        "colsample_bytree": 0.8, "min_child_weight": 8, "random_state": 0, "n_jobs": 4,
    }  # fmt: skip
    if classify:
        return xgb.XGBClassifier(**common, eval_metric="logloss")
    return xgb.XGBRegressor(**common)


def export(model: Any, x: Any) -> dict[str, Any]:
    """XGBoost trees as plain lists, checked against XGBoost's own output and SHAP values."""
    booster = model.get_booster()
    booster.feature_names = None
    trees = []
    for dump in booster.get_dump(dump_format="json", with_stats=True):
        nodes: dict[int, dict[str, Any]] = {}

        def visit(n: dict[str, Any], nodes: dict[int, dict[str, Any]] = nodes) -> None:
            nodes[n["nodeid"]] = n
            for c in n.get("children", []):
                visit(c)

        visit(json.loads(dump))
        order = sorted(nodes)
        at = {node: i for i, node in enumerate(order)}
        rows = [nodes[i] for i in order]
        trees.append([
            [int(n["split"][1:]) if "split" in n else -1 for n in rows],
            [float(np.float32(n.get("split_condition", 0.0))) for n in rows],
            [at[n["yes"]] if "yes" in n else 0 for n in rows],
            [at[n["no"]] if "no" in n else 0 for n in rows],
            [round(float(n.get("leaf", 0.0)), 6) for n in rows],
            [round(float(n["cover"]), 2) for n in rows],
        ])  # fmt: skip
    sample = xgb.DMatrix(x[:: max(1, len(x) // 60)])
    theirs = booster.predict(sample, output_margin=True)
    forest = Forest(0.0, [Forest.load({"base": 0.0, "trees": [t]}).trees[0] for t in trees])
    raw = [forest.raw([float(v) for v in row]) for row in x[:: max(1, len(x) // 60)]]
    base = float(np.mean(theirs - raw))
    out = {"base": base, "trees": trees}
    check = Forest.load(out)
    contribs = booster.predict(sample, pred_contribs=True)
    for row, want, shap in zip(x[:: max(1, len(x) // 60)], theirs, contribs, strict=True):
        values = [float(v) for v in row]
        assert abs(check.raw(values) - want) < 2e-3, "exported trees disagree with XGBoost"
        mean, phi = check.contributions(values)
        assert abs(mean - shap[-1]) < 5e-3 and np.abs(np.array(phi) - shap[:-1]).max() < 5e-3, (
            "SHAP values disagree with XGBoost"
        )
    return out


def score_drives(drives: list[dict[str, Any]], score: Callable[[Any], Any]) -> list[Any]:
    counts = [len(d["rows"]) for d in drives]
    scores = score(np.concatenate([np.array(d["rows"]) for d in drives]))
    return np.split(scores, np.cumsum(counts)[:-1])


def drive_alerts(
    drives: list[dict[str, Any]], scores: list[Any], fault: Fault, threshold: float
) -> dict[str, Any]:
    """What a driver would experience: first warning per drive against what happened."""
    leads, early, false, unconfirmed, alarmed, found, faulty, delays = [], 0, 0, 0, 0, 0, 0, []
    for d, s in zip(drives, scores, strict=True):
        alarm = d["alarms"].get(fault.value)
        hits = np.flatnonzero(s >= threshold)
        first = d["times"][hits[0]] if len(hits) else None
        broken = fault.value in d["real"]
        faulty += broken
        alarmed += alarm is not None
        if first is None:
            continue
        onset = d["onset"] if broken else None
        if onset is not None and first >= onset:
            found += 1
            delays.append(first - onset)
            if alarm is None:
                unconfirmed += 1
            elif first < alarm:
                early += 1
                leads.append(alarm - first)
        else:
            false += 1
    hours = len(drives) * DURATION / 3600
    return {
        "faulty_drives": faulty, "alarmed_drives": alarmed, "warned_early": early,
        "warned_when_physics_stayed_silent": unconfirmed, "faults_found": found,
        "false_warnings": false, "false_warnings_per_hour": round(false / hours, 3),
        "median_lead_s": float(np.median(leads)) if leads else None,
        "median_delay_s": float(np.median(delays)) if delays else None,
    }  # fmt: skip


def pick_threshold(drives: Any, scores: list[Any], fault: Fault, values: Any) -> float:
    """Lowest threshold that keeps false warnings within budget on the calibration drives."""
    for q in np.unique(np.quantile(values, np.linspace(0.5, 0.9995, 160))):
        got = drive_alerts(drives, scores, fault, float(q))
        if got["false_warnings_per_hour"] <= MAX_FALSE_PER_HOUR:
            return float(q)
    return float(np.max(values))


def straight_line(system: str, horizon: int) -> Callable[[Any], Any]:
    value, trend = MARGIN[system]

    def score(x: Any) -> Any:
        if trend is None:  # the cooling alarm integrates excess heat above a tolerated 5 C
            return x[:, COL[value]] + (x[:, COL["motor_excess_30s"]] - 5.0) * horizon / 250.0
        return x[:, COL[value]] + x[:, COL[trend]] * horizon / 60.0

    return score


def row_metrics(y: Any, s: Any, threshold: float) -> dict[str, Any]:
    p, r, f, _ = precision_recall_fscore_support(
        y, s >= threshold, average="binary", zero_division=0
    )
    return {
        "roc_auc": round(roc_auc_score(y, s), 4), "pr_auc": round(average_precision_score(y, s), 4),
        "precision": round(p, 3), "recall": round(r, 3), "f1": round(f, 3),
        "confusion": confusion_matrix(y, s >= threshold).tolist(),
    }  # fmt: skip


def regression_rows(drives: Any, horizon: int, kind: str) -> tuple[Any, Any, Any]:
    x, y, now = [], [], []
    for d in drives:
        for t, row in zip(d["times"], d["rows"], strict=True):
            if t + horizon >= DURATION:
                break
            x.append(row)
            if kind == "temp":
                now.append(d["temp"][t])
                y.append(d["temp"][t + horizon])
            else:
                now.append(float(np.mean(d["power"][t - 59 : t + 1])))
                y.append(float(np.mean(d["power"][t + 1 : t + 1 + horizon])))
    return np.array(x), np.array(y), np.array(now)


def main() -> None:
    started = time.time()
    data: dict[str, list[dict[str, Any]]] = {}
    with ProcessPoolExecutor(max_workers=max(1, (os.cpu_count() or 2) - 2)) as pool:
        for name, (first, n) in SPLITS.items():
            jobs = [(s, seed) for s in SCENARIOS for seed in range(first, first + n)]
            data[name] = list(pool.map(one_drive, jobs, chunksize=16))
    print(f"simulated {sum(map(len, data.values()))} drives in {time.time() - started:.0f}s")

    models: dict[str, Any] = {"features": list(FEATURE_IDS), "alarms": {}, "forecasts": {}}
    report: dict[str, Any] = {
        "drives": {k: len(v) for k, v in data.items()}, "drive_seconds": DURATION,
        "false_warning_budget_per_hour": MAX_FALSE_PER_HOUR, "alarms": {}, "forecasts": {},
    }  # fmt: skip
    fixtures = []
    for system, fault in SYSTEMS.items():
        models["alarms"][system], report["alarms"][system] = {}, {}
        for horizon in HORIZONS:
            xt, yt, _ = table(data["train"], fault, horizon)
            xc, yc, _ = table(data["calibration"], fault, horizon)
            xs, ys, _ = table(data["test"], fault, horizon)
            tree = boosted(True).fit(xt, yt)
            margin = lambda x, m=tree: m.predict(x, output_margin=True)  # noqa: E731
            platt = LogisticRegression().fit(margin(xc).reshape(-1, 1), yc)
            a, b = float(platt.coef_[0][0]), float(platt.intercept_[0])
            linear = make_pipeline(StandardScaler(), LogisticRegression(max_iter=2000)).fit(xt, yt)
            quiet = IsolationForest(n_estimators=100, random_state=0, n_jobs=4).fit(xt[yt == 0])
            contenders: dict[str, Callable[[Any], Any]] = {
                "Straight-line trend": straight_line(system, horizon),
                "Isolation forest": lambda x, m=quiet: -m.score_samples(x),
                "Logistic regression": lambda x, m=linear: m.predict_proba(x)[:, 1],
                "XGBoost": lambda x, m=margin, a=a, b=b: 1 / (1 + np.exp(-(a * m(x) + b))),
            }
            entry: dict[str, Any] = {
                "rows": len(ys), "positive_share": round(float(ys.mean()), 4), "models": {},
            }  # fmt: skip
            for name, score in contenders.items():
                threshold = pick_threshold(
                    data["calibration"], score_drives(data["calibration"], score), fault, score(xc)
                )
                s = score(xs)
                entry["models"][name] = {
                    "threshold": round(threshold, 4), **row_metrics(ys, s, threshold),
                    **drive_alerts(
                        data["test"], score_drives(data["test"], score), fault, threshold
                    ),
                }  # fmt: skip
                if name in ("Logistic regression", "XGBoost"):
                    entry["models"][name]["brier"] = round(brier_score_loss(ys, s), 5)
            p = contenders["XGBoost"](xs)
            # The app warns when an alarm is more likely than not, which people can interpret.
            entry["in_app"] = {
                "threshold": IN_APP, **row_metrics(ys, p, IN_APP),
                **drive_alerts(data["test"], score_drives(data["test"], contenders["XGBoost"]),
                               fault, IN_APP),
            }  # fmt: skip
            edges = np.array([0, 0.02, 0.1, 0.3, 0.5, 0.7, 0.9, 1.0001])
            entry["reliability"] = [
                {"predicted": round(float(p[m].mean()), 3),
                 "observed": round(float(ys[m].mean()), 3), "n": int(m.sum())}
                for lo, hi in pairwise(edges)
                if (m := (p >= lo) & (p < hi)).sum() >= 20
            ]  # fmt: skip
            exported = export(tree, xs)
            forest = Forest.load(exported)
            gain = np.abs(
                tree.get_booster().predict(xgb.DMatrix(xs[::20]), pred_contribs=True)[:, :-1]
            ).mean(axis=0)
            entry["importance"] = {
                FEATURE_IDS[i]: round(float(gain[i]), 3) for i in np.argsort(-gain)[:8]
            }
            models["alarms"][system][str(horizon)] = {
                **exported, "a": round(a, 5), "b": round(b, 5),
                "threshold": IN_APP,
            }  # fmt: skip
            row = xs[int(np.argmax(ys))]
            fixtures.append({
                "system": system, "horizon": horizon, "x": [float(v) for v in row],
                "raw": float(margin(row.reshape(1, -1))[0]),
                "shap": [float(v) for v in tree.get_booster().predict(
                    xgb.DMatrix(row.reshape(1, -1)), pred_contribs=True)[0]],
            })  # fmt: skip
            assert (
                abs(sigmoid(a * forest.raw(fixtures[-1]["x"]) + b) - p[int(np.argmax(ys))]) < 1e-3
            )
            report["alarms"][system][str(horizon)] = entry
            print(system, horizon, {k: v["pr_auc"] for k, v in entry["models"].items()})

    for kind, horizons in (("temp", HORIZONS), ("power", (120,))):
        for horizon in horizons:
            xt, yt, nt = regression_rows(data["train"], horizon, kind)
            xs, ys, ns = regression_rows(data["test"], horizon, kind)
            tree = boosted(False).fit(xt, yt - nt)
            scale = 1.8 if kind == "temp" else 1.0
            errors = {"Assume no change": ns - ys, "XGBoost": ns + tree.predict(xs) - ys}
            key = f"{kind}_{horizon}"
            residual = np.abs(errors["XGBoost"]) * scale
            report["forecasts"][key] = {
                "unit": "°F" if kind == "temp" else "kW", "rows": len(ys),
                "models": {
                    n: {"mae": round(float(np.abs(e).mean()) * scale, 2),
                        "rmse": round(float(np.sqrt((e**2).mean())) * scale, 2)}
                    for n, e in errors.items()
                },
                "p90_error": round(float(np.quantile(residual, 0.9)), 2),
            }  # fmt: skip
            models["forecasts"][key] = {
                **export(tree, xs), "p90_error": report["forecasts"][key]["p90_error"],
            }  # fmt: skip
            print(key, report["forecasts"][key]["models"])

    data_dir = ROOT / "data"
    (data_dir / "models.json").write_text(json.dumps(models, separators=(",", ":")))
    (data_dir / "model_report.json").write_text(json.dumps(report, indent=1) + "\n")
    (ROOT / "tests" / "tree_fixtures.json").write_text(json.dumps(fixtures))
    print(f"done in {time.time() - started:.0f}s, models.json "
          f"{(data_dir / 'models.json').stat().st_size / 1024:.0f} KB")  # fmt: skip


if __name__ == "__main__":
    main()
