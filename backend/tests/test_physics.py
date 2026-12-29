import pytest

from vehicle_intel import physics
from vehicle_intel.spec import R1T_LIKE as SPEC


def range_mi(mph: float, temp_c: float = 20.0) -> float:
    return SPEC.usable_kwh * 1000 / physics.consumption_wh_per_mi(SPEC, mph, temp_c)


def test_steady_60_mph_reproduces_the_published_range():
    assert range_mi(60) == pytest.approx(SPEC.epa_range_mi, rel=0.05)


def test_faster_and_colder_both_cost_range():
    assert range_mi(75) < range_mi(65) < range_mi(55)
    assert range_mi(60, -10) < range_mi(60, 20)


def test_descending_charges_the_pack_but_returns_less_than_climbing_cost():
    def power(grade: float) -> float:
        return physics.battery_power(SPEC, physics.road_load(SPEC, 25, grade=grade).total * 25, 0)

    assert power(-0.06) < 0 < power(0.06)
    assert power(0.06) + power(-0.06) > 0


def test_tailwind_reduces_drag():
    calm = physics.road_load(SPEC, 25).aero
    assert physics.road_load(SPEC, 25, headwind=-5).aero < calm
    assert physics.road_load(SPEC, 25, headwind=5).aero > calm


def test_pack_current_satisfies_the_power_equation():
    i = physics.pack_current(380, 0.05, 60_000)
    assert (380 - i * 0.05) * i == pytest.approx(60_000, rel=1e-6)
