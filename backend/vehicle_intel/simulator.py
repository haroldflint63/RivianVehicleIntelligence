"""Seeded one-second vehicle simulator with labelled faults.

A drive is a pure function of (scenario, seed, duration). The same inputs always give
the same sensor readings, so the API can stay stateless and every bug is replayable.

The simulated truck is deliberately not identical to the one the detectors assume:
drag, cooling, heat loss and pack resistance each vary per seed, and every sensor is noisy.
"""

import random
from collections.abc import Iterator
from dataclasses import dataclass
from enum import StrEnum

from . import physics
from .spec import R1T_LIKE, VehicleSpec


class Fault(StrEnum):
    NONE = "none"
    COOLING = "motor_cooling"
    SENSOR = "motor_temp_sensor"
    TIRE = "tire_leak"
    BATTERY = "pack_resistance"
    PACK_HEAT = "pack_overheat"


@dataclass(frozen=True)
class Scenario:
    id: str
    name: str
    summary: str
    fault: Fault
    outside_c: float = 20.0
    climb: bool = False
    start_soc: float = 0.78
    demo_seed: int = 1  # a clear example, shown first in the app
    style: str = "mixed"  # mixed | city | highway
    second: Fault = Fault.NONE  # starts SECOND_DELAY_S after the first
    # The detection benchmark scores a fixed set, so its results stay comparable over time.
    scored: bool = True


SECOND_DELAY_S = 90

SCENARIOS: dict[str, Scenario] = {
    s.id: s
    for s in (
        Scenario(
            "cooling_failure",
            "Motor cooling failure",
            "The coolant pump fades. Motor temperature creeps up too slowly for a simple "
            "threshold on sudden change to notice.",
            Fault.COOLING,
            demo_seed=51,
        ),
        Scenario(
            "sensor_glitch",
            "Faulty temperature sensor",
            "The motor is fine but its sensor sends short, impossible spikes. The right "
            "answer is to blame the sensor, not stop the truck.",
            Fault.SENSOR,
        ),
        Scenario(
            "tire_leak",
            "Slow tire leak",
            "One tire loses pressure while the other three warm up and gain it.",
            Fault.TIRE,
            demo_seed=6,
        ),
        Scenario(
            "battery_wear",
            "Weak battery cells",
            "Internal resistance climbs, so voltage sags more than it should under load.",
            Fault.BATTERY,
            demo_seed=11,
        ),
        Scenario(
            "mountain_climb",
            "Healthy mountain climb",
            "A long grade heats the motor for a good reason. Nothing is broken, so nothing "
            "should be reported.",
            Fault.NONE,
            climb=True,
        ),
        Scenario(
            "winter_drive",
            "Healthy winter drive",
            "A cold pack looks weak and range drops. The truck is healthy.",
            Fault.NONE,
            outside_c=-12.0,
        ),
        Scenario(
            "normal",
            "Healthy commute",
            "Mixed city and highway driving in mild weather.",
            Fault.NONE,
        ),
        Scenario(
            "city",
            "Healthy city drive",
            "Stop and go. Low speed and frequent regeneration make this the most efficient drive.",
            Fault.NONE,
            style="city",
            scored=False,
        ),
        Scenario(
            "highway",
            "Healthy highway drive",
            "Steady high speed. Air drag dominates, so energy use climbs.",
            Fault.NONE,
            style="highway",
            scored=False,
        ),
        Scenario(
            "extreme_heat",
            "Healthy drive in extreme heat",
            "At 108 °F the motor runs hot and the air conditioning works hard. Nothing is broken.",
            Fault.NONE,
            outside_c=42.0,
            scored=False,
        ),
        Scenario(
            "multi_fault",
            "Two faults at once",
            "The coolant pump fades, then a tire starts to leak. Each needs its own alert.",
            Fault.COOLING,
            demo_seed=46,
            second=Fault.TIRE,
            scored=False,
        ),
    )
}


@dataclass(frozen=True)
class Reading:
    """What the vehicle's sensors report at one instant."""

    t: int
    speed_mps: float
    accel_mps2: float
    grade: float
    outside_c: float
    power_w: float
    current_a: float
    voltage_v: float
    soc: float
    motor_temp_c: float
    pack_temp_c: float
    tires_psi: tuple[float, float, float, float]


@dataclass(frozen=True)
class Truth:
    """What is really happening. Used for scoring only; detectors never see it."""

    fault: Fault
    onset_s: int | None


@dataclass(frozen=True)
class Injection:
    """A fault someone switches on during a live drive. Always a serious one."""

    fault: Fault
    at: int


def ground_truth(scenario: Scenario, seed: int) -> Truth:
    if scenario.fault is Fault.NONE:
        return Truth(Fault.NONE, None)
    return Truth(scenario.fault, random.Random(f"onset:{scenario.id}:{seed}").randint(240, 330))


def _speed_targets(
    rng: random.Random, duration: int, climb: bool, style: str = "mixed"
) -> list[float]:
    targets: list[float] = []
    while len(targets) < duration:
        if climb:
            mph, hold = rng.uniform(52, 64), rng.randint(50, 110)
        elif style == "city":
            mph, hold = rng.choice([0.0, 20.0, 25.0, 30.0, 35.0]), rng.randint(12, 45)
        elif style == "highway":
            mph, hold = rng.uniform(66, 76), rng.randint(60, 150)
        elif rng.random() < 0.35:
            mph, hold = rng.choice([0.0, 25.0, 35.0, 42.0]), rng.randint(15, 45)
        else:
            mph, hold = rng.uniform(50, 72), rng.randint(50, 130)
        targets.extend([mph * physics.MPS_PER_MPH] * hold)
    return targets[:duration]


def _grades(rng: random.Random, duration: int, climb: bool) -> list[float]:
    grades: list[float] = []
    while len(grades) < duration:
        steep = climb and 150 < len(grades) < 1500
        value = rng.uniform(0.045, 0.065) if steep else rng.uniform(-0.015, 0.015)
        grades.extend([value] * rng.randint(40, 100))
    smooth, out = grades[0], []
    for g in grades[:duration]:
        smooth += (g - smooth) * 0.08
        out.append(smooth)
    return out


def simulate(
    scenario: Scenario,
    seed: int,
    duration: int = 720,
    spec: VehicleSpec = R1T_LIKE,
    injection: Injection | None = None,
) -> Iterator[Reading]:
    """An injection changes nothing before its start time, so a live drive can be rebuilt
    from its seed and injections and will match what was already streamed."""
    rng = random.Random(f"{scenario.id}:{seed}")
    truth = Truth(injection.fault, injection.at) if injection else ground_truth(scenario, seed)
    onset = truth.onset_s if truth.onset_s is not None else duration + 1

    # This particular truck differs from the nominal one.
    drag = rng.gauss(1.0, 0.08)
    cooling = spec.motor_cooling_w_per_k * rng.gauss(1.0, 0.08)
    losses = spec.motor_loss_fraction * rng.gauss(1.0, 0.08)
    pack_r = rng.gauss(1.0, 0.07)
    tire_offsets = [rng.gauss(0.0, 0.6) for _ in range(4)]

    # Fault severity runs from serious to barely there, so some faults are genuinely hard.
    cooling_left = rng.uniform(0.05, 0.75)
    leak_rate = rng.uniform(0.15, 2.5) / 60.0
    leak_tire = rng.randrange(4)
    r_growth = rng.uniform(0.2, 1.2)
    if injection:
        cooling_left, leak_rate, r_growth = 0.05, 2.2 / 60.0, 1.1
    glitch_until, glitch_size, next_glitch = -1, 0.0, onset

    targets = _speed_targets(rng, duration, scenario.climb, scenario.style)
    grades = _grades(rng, duration, scenario.climb)

    speed, soc = targets[0], scenario.start_soc + rng.uniform(-0.05, 0.05)
    outside = scenario.outside_c + rng.uniform(-3.0, 3.0)
    pack_temp = max(outside, -30.0) if outside < 10 else 24.0
    motor_temp = outside + 38.0
    tire_heat = 0.0
    leaked = 0.0

    for t in range(duration):
        accel = max(-2.2, min(1.8, (targets[t] - speed) * 0.35))
        speed = max(0.0, speed + accel)
        load = physics.road_load(spec, speed, accel, grades[t], outside)
        wheel = (load.total + load.aero * (drag - 1.0)) * speed
        power = physics.battery_power(spec, wheel, spec.base_aux_w + physics.hvac_power(outside))

        since = {truth.fault: t - onset}
        if scenario.second is not Fault.NONE and not injection:
            since[scenario.second] = t - onset - SECOND_DELAY_S

        # Motor heat balance
        conductance = cooling
        if since.get(Fault.COOLING, -1) >= 0:
            fade = min(1.0, since[Fault.COOLING] / 60.0)
            conductance *= 1.0 - fade * (1.0 - cooling_left)
        heat = abs(wheel) * losses + 300.0
        cooled = conductance * (motor_temp - (outside + 12.0))
        motor_temp += (heat - cooled) / spec.motor_heat_capacity_j_per_k

        # Battery
        resistance = physics.pack_resistance(spec, pack_temp) * pack_r
        if since.get(Fault.BATTERY, -1) >= 0:
            resistance *= 1.0 + r_growth * min(1.0, since[Fault.BATTERY] / 120.0)
        ocv = physics.open_circuit_voltage(spec, soc)
        current = physics.pack_current(ocv, resistance, power)
        voltage = ocv - current * resistance
        soc = max(0.0, soc - current * ocv / 3.6e6 / spec.usable_kwh)
        pack_heat = physics.pack_heat(current, resistance, pack_temp)
        if since.get(Fault.PACK_HEAT, -1) >= 0:
            pack_heat += 45_000.0 * min(1.0, since[Fault.PACK_HEAT] / 60.0)
        pack_temp += pack_heat / physics.PACK_J_PER_K

        # Tires warm with speed and gain pressure
        tire_heat += (min(speed / 30.0, 1.0) * 3.0 - tire_heat) / 400.0
        if since.get(Fault.TIRE, -1) >= 0:
            leaked += leak_rate
        tires = [
            spec.tire_pressure_psi + tire_offsets[i] + tire_heat + rng.gauss(0.0, 0.15)
            for i in range(4)
        ]
        tires[leak_tire] -= leaked

        # Temperature sensor
        reported = motor_temp + rng.gauss(0.0, 0.5)
        if truth.fault is Fault.SENSOR and t >= next_glitch:
            glitch_until = t + rng.randint(1, 3)
            glitch_size = rng.uniform(40.0 if injection else 5.0, 90.0)
            next_glitch = t + rng.randint(45, 100)
        if t < glitch_until:
            reported += glitch_size

        yield Reading(
            t=t,
            speed_mps=speed,
            accel_mps2=accel,
            grade=grades[t],
            outside_c=outside + rng.gauss(0.0, 0.1),
            power_w=power + rng.gauss(0.0, 150.0),
            current_a=current + rng.gauss(0.0, 0.8),
            voltage_v=voltage + rng.gauss(0.0, 0.3),
            soc=soc,
            motor_temp_c=reported,
            pack_temp_c=pack_temp + rng.gauss(0.0, 0.2),
            tires_psi=(tires[0], tires[1], tires[2], tires[3]),
        )
