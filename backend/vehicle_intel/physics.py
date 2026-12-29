"""Road-load, battery and cabin energy equations. Pure functions, SI units."""

import math
from dataclasses import dataclass

from .spec import VehicleSpec

G = 9.81
MPS_PER_MPH = 0.44704
M_PER_MI = 1609.344


@dataclass(frozen=True)
class RoadLoad:
    """Force at the wheels, in newtons, split by cause."""

    aero: float
    rolling: float
    grade: float
    inertia: float

    @property
    def total(self) -> float:
        return self.aero + self.rolling + self.grade + self.inertia


def air_density(temp_c: float, elevation_m: float = 0.0) -> float:
    pressure = 101_325.0 * math.exp(-elevation_m / 8_400.0)
    return pressure / (287.05 * (temp_c + 273.15))


def road_load(
    spec: VehicleSpec,
    speed: float,
    accel: float = 0.0,
    grade: float = 0.0,
    temp_c: float = 20.0,
    elevation_m: float = 0.0,
    headwind: float = 0.0,
) -> RoadLoad:
    air_speed = speed + headwind
    aero = 0.5 * air_density(temp_c, elevation_m) * spec.cd_a_m2 * air_speed * abs(air_speed)
    # Tires are stiffer when cold: roughly 0.5% more rolling loss per degree below 20 C.
    cold = 1.0 + 0.005 * max(0.0, 20.0 - temp_c)
    slope = math.atan(grade)
    moving = 1.0 if speed > 0.1 else 0.0
    return RoadLoad(
        aero=aero,
        rolling=spec.crr * cold * spec.mass_kg * G * math.cos(slope) * moving,
        grade=spec.mass_kg * G * math.sin(slope) * moving,
        inertia=spec.mass_kg * accel,
    )


def hvac_power(outside_c: float) -> float:
    """Cabin heating or cooling in watts. Grows with distance from a comfortable 20 C."""
    if outside_c < 18.0:
        return min(6_000.0, (18.0 - outside_c) * 130.0)
    if outside_c > 23.0:
        return min(4_000.0, (outside_c - 23.0) * 120.0)
    return 0.0


def battery_power(spec: VehicleSpec, wheel_power: float, aux_power: float) -> float:
    """Battery output in watts. Negative means the pack is charging through regen."""
    if wheel_power >= 0.0:
        return wheel_power / spec.drive_efficiency + aux_power
    return max(wheel_power * spec.regen_efficiency, -spec.max_regen_w) + aux_power


def consumption_wh_per_mi(spec: VehicleSpec, speed_mph: float, temp_c: float = 20.0) -> float:
    """Steady-state consumption on a flat road."""
    speed = speed_mph * MPS_PER_MPH
    wheel = road_load(spec, speed, temp_c=temp_c).total * speed
    watts = battery_power(spec, wheel, spec.base_aux_w + hvac_power(temp_c))
    return watts / speed_mph


def open_circuit_voltage(spec: VehicleSpec, soc: float) -> float:
    return spec.ocv_empty_v + (spec.ocv_full_v - spec.ocv_empty_v) * soc


def pack_resistance(spec: VehicleSpec, pack_temp_c: float) -> float:
    """Internal resistance rises as the pack gets colder."""
    return spec.pack_resistance_ohm * (1.0 + 0.015 * max(0.0, 25.0 - pack_temp_c))


PACK_J_PER_K = 700_000.0


def pack_heat(current: float, resistance: float, pack_temp_c: float) -> float:
    """Heat into the pack in watts: resistance, plus the heater when it is cold."""
    return current * current * resistance + 900.0 * (pack_temp_c < 15.0)


def pack_current(ocv: float, resistance: float, power: float) -> float:
    """Solve P = (OCV - I*R) * I for the physically meaningful current."""
    disc = max(0.0, ocv * ocv - 4.0 * resistance * power)
    return (ocv - math.sqrt(disc)) / (2.0 * resistance)
