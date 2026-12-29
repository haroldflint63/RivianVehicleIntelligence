"""Runs a scenario through every monitor and returns a replayable trace."""

from dataclasses import dataclass

from . import physics
from .detectors import (
    ColdPackAdvisor,
    Detector,
    Event,
    MotorThermalMonitor,
    PackResistanceMonitor,
    PackThermalMonitor,
    TirePressureMonitor,
)
from .simulator import SCENARIOS, Injection, Reading, Scenario, Truth, ground_truth, simulate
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


class Tracker:
    """Everything the truck works out from its sensors, one reading at a time."""

    def __init__(self) -> None:
        self.thermal = MotorThermalMonitor()
        self.tires = TirePressureMonitor()
        self.pack = PackResistanceMonitor()
        self._monitors: list[Detector] = [
            self.thermal,
            self.tires,
            self.pack,
            PackThermalMonitor(),
            ColdPackAdvisor(),
        ]
        self._range = RangeEstimator()
        self.expected_motor_c = 0.0
        self.range_mi = 0.0

    def update(self, r: Reading) -> list[Event]:
        events = [e for m in self._monitors if (e := m.update(r))]
        baseline = self.thermal.baseline_c
        self.expected_motor_c = r.motor_temp_c if baseline is None else baseline
        self.range_mi = self._range.update(r)
        return events


@dataclass(frozen=True)
class Drive:
    scenario: Scenario
    seed: int
    truth: Truth
    readings: list[Reading]
    expected_motor_c: list[float]
    range_mi: list[float]
    events: list[Event]


def run_drive(
    scenario_id: str, seed: int, duration: int = 720, injection: Injection | None = None
) -> Drive:
    scenario = SCENARIOS[scenario_id]
    truth = Truth(injection.fault, injection.at) if injection else ground_truth(scenario, seed)
    tracker = Tracker()
    drive = Drive(scenario, seed, truth, [], [], [], [])
    for r in simulate(scenario, seed, duration, injection=injection):
        drive.readings.append(r)
        drive.events.extend(tracker.update(r))
        drive.expected_motor_c.append(tracker.expected_motor_c)
        drive.range_mi.append(tracker.range_mi)
    return drive
