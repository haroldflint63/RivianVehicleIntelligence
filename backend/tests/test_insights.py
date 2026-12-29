"""Early-warning models: they must match XGBoost, never see the future, never overrule physics."""

import json
from dataclasses import replace
from pathlib import Path

import pytest

from vehicle_intel.drive import run_drive
from vehicle_intel.insights import (
    HORIZONS,
    SYSTEMS,
    alarm_times,
    explain,
    insights,
    load_models,
    model_report,
)
from vehicle_intel.simulator import SCENARIOS

FIXTURES = json.loads((Path(__file__).parent / "tree_fixtures.json").read_text())


@pytest.mark.parametrize("case", FIXTURES, ids=lambda c: f"{c['system']}-{c['horizon']}")
def test_predictions_and_shap_match_xgboost(case):
    forest = load_models()[0][case["system"]][case["horizon"]].forest
    assert forest.raw(case["x"]) == pytest.approx(case["raw"], abs=2e-3)
    mean, phi = forest.contributions(case["x"])
    assert [*phi, mean] == pytest.approx(case["shap"], abs=5e-3)
    assert mean + sum(phi) == pytest.approx(forest.raw(case["x"]), abs=1e-6)


@pytest.mark.parametrize("scenario", ["cooling_failure", "tire_leak", "battery_wear"])
def test_forecasts_use_no_future_readings(scenario):
    """Cutting the drive short must not change a single earlier forecast."""
    full = run_drive(scenario, SCENARIOS[scenario].demo_seed)
    cut = 400
    short = replace(
        full, readings=full.readings[:cut], events=[e for e in full.events if e.t < cut]
    )
    a, b = insights(full), insights(short)
    n = len(b["t"])
    assert a["t"][:n] == b["t"] and a["health"][:n] == b["health"]
    assert a["motor_forecast_f"]["60"]["values"][:n] == b["motor_forecast_f"]["60"]["values"]
    for s in SYSTEMS:
        assert a["systems"][s]["risk"]["60"][:n] == b["systems"][s]["risk"]["60"]


@pytest.mark.parametrize(
    "scenario,system",
    [("cooling_failure", "cooling"), ("tire_leak", "tire"), ("battery_wear", "battery")],
)
def test_risk_rises_before_the_physics_alarm_and_stops_there(scenario, system):
    d = run_drive(scenario, SCENARIOS[scenario].demo_seed)
    r = insights(d)
    alarm = alarm_times(d.events)[system]
    risk = r["systems"][system]["risk"]["60"]
    early = [t for t, p in zip(r["t"], risk, strict=True) if p is not None and p >= 0.5]
    assert early and early[0] < alarm
    assert all(p is None for t, p in zip(r["t"], risk, strict=True) if t >= alarm)
    assert r["health"][-1] <= 50


@pytest.mark.parametrize("scenario", ["city", "highway", "extreme_heat", "normal", "winter_drive"])
def test_healthy_drives_stay_calm(scenario):
    r = insights(run_drive(scenario, 1))
    assert min(r["health"]) >= 60
    for s in SYSTEMS:
        assert max(r["systems"][s]["risk"]["60"]) < 0.5


def test_two_faults_are_both_named():
    d = run_drive("multi_fault", SCENARIOS["multi_fault"].demo_seed)
    assert set(alarm_times(d.events)) == {"cooling", "tire"}


def test_an_explanation_names_the_reading_behind_the_risk():
    d = run_drive("cooling_failure", 51)
    e = explain(d, 420, "cooling", 60)
    assert not e["confirmed"] and e["risk"] > 0.9
    assert e["contributions"][0]["feature"].startswith("motor_")
    assert e["alternatives"] and e["next_step"]
    after = explain(d, 700, "cooling", 60)
    assert (
        after["confirmed"] and after["evidence"] and after["t"] < alarm_times(d.events)["cooling"]
    )
    assert explain(d, 60, "cooling", 60)["risk"] is None


def test_report_covers_every_model_and_stays_good_enough():
    """Guards the committed results. Retraining that makes warnings worse fails here."""
    report = model_report()
    for s in SYSTEMS:
        for h in HORIZONS:
            app = report["alarms"][s][str(h)]["in_app"]
            assert app["false_warnings_per_hour"] <= 0.1
            assert app["warned_early"] / app["alarmed_drives"] >= 0.7
        ours = report["alarms"][s]["60"]["models"]["XGBoost"]["pr_auc"]
        assert ours > report["alarms"][s]["60"]["models"]["Isolation forest"]["pr_auc"]
