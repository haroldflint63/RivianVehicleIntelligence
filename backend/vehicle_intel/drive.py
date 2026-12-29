"""Runs a scenario through every monitor and returns a replayable trace."""

from dataclasses import dataclass

from . import physics
from .detectors import (
    ColdPackAdvisor,
    Detector,
    Event,
    MotorThermalMonitor,
    PackResistanceMonitor,
    TirePressureMonitor,
)
from .simulator import SCENARIOS, Reading, Scenario, Truth, ground_truth, simulate
from .spec import R1T_LIKE


class RangeEstimator:
    """Blends the EPA figure with what this drive has actually used."""

    MEMORY_MI = 12.0

    def __init__(self) -> None:
        self._miles = self.MEMORY_MI
        self._wh = R1T_LIKE.usable_kwh * 1000 / R1T_LIKE.epa_range_mi * self.MEMORY_MI

    def update(self, r: Reading) -> float:
        miles = r.speed_mps / physics.M_PER_MI
        keep = 1.0 - miles / self.MEMORY_MI
        self._miles = self._miles * keep + miles
        self._wh = self._wh * keep + r.power_w / 3600.0
        return r.soc * R1T_LIKE.usable_kwh * 1000 / max(self._wh / self._miles, 50.0)


@dataclass(frozen=True)
class Drive:
    scenario: Scenario
    seed: int
    truth: Truth
    readings: list[Reading]
    expected_motor_c: list[float]
    range_mi: list[float]
    events: list[Event]


def run_drive(scenario_id: str, seed: int, duration: int = 720) -> Drive:
    scenario = SCENARIOS[scenario_id]
    thermal = MotorThermalMonitor()
    monitors: list[Detector] = [
        thermal,
        TirePressureMonitor(),
        PackResistanceMonitor(),
        ColdPackAdvisor(),
    ]
    estimator = RangeEstimator()
    readings: list[Reading] = []
    expected: list[float] = []
    ranges: list[float] = []
    events: list[Event] = []
    for r in simulate(scenario, seed, duration):
        readings.append(r)
        events.extend(e for m in monitors if (e := m.update(r)))
        expected.append(thermal.expected_c if thermal.expected_c is not None else r.motor_temp_c)
        ranges.append(estimator.update(r))
    return Drive(scenario, seed, ground_truth(scenario, seed), readings, expected, ranges, events)
