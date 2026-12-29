import pytest

from vehicle_intel.detectors import MotorThermalMonitor, ZScoreBaseline
from vehicle_intel.drive import run_drive
from vehicle_intel.simulator import SCENARIOS, Fault, simulate


def test_same_seed_same_drive():
    assert run_drive("cooling_failure", 5) == run_drive("cooling_failure", 5)
    assert run_drive("cooling_failure", 5) != run_drive("cooling_failure", 6)


@pytest.mark.parametrize("scenario", [s for s in SCENARIOS.values() if s.fault is not Fault.NONE])
def test_showcase_drive_names_the_right_fault_after_it_starts(scenario):
    d = run_drive(scenario.id, scenario.demo_seed)
    claims = [e for e in d.events if e.fault is not Fault.NONE]
    expected = [f for f in (scenario.fault, scenario.second) if f is not Fault.NONE]
    assert [e.fault for e in claims] == expected
    assert d.truth.onset_s is not None and claims[0].t >= d.truth.onset_s


@pytest.mark.parametrize("scenario", [s for s in SCENARIOS.values() if s.fault is Fault.NONE])
def test_healthy_showcase_drives_raise_no_fault(scenario):
    d = run_drive(scenario.id, scenario.demo_seed)
    assert not [e for e in d.events if e.fault is not Fault.NONE]


def test_sensor_spikes_do_not_leak_into_the_cooling_check():
    for seed in range(30):
        assert Fault.COOLING not in {e.fault for e in run_drive("sensor_glitch", seed).events}


def test_baseline_cries_wolf_on_a_healthy_climb():
    """The reason the original detector was replaced."""
    readings = list(simulate(SCENARIOS["mountain_climb"], 1))
    baseline, physics_based = ZScoreBaseline(), MotorThermalMonitor()
    assert sum(baseline.update(r) is not None for r in readings) >= 3
    assert sum(physics_based.update(r) is not None for r in readings) == 0


def test_cooling_alert_explains_itself():
    d = run_drive("cooling_failure", SCENARIOS["cooling_failure"].demo_seed)
    evidence = next(e for e in d.events if e.code == "THERM-01").evidence
    assert float(evidence["measured_f"]) > float(evidence["expected_f"])
    assert float(evidence["minutes_to_limit"]) > 0
