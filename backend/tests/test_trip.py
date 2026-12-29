import pytest

from vehicle_intel import trip
from vehicle_intel.trip import Interval, Station, Unknowns

STEP = 2_000.0


def road(km: int, temp_c: float = 20.0, headwind: float = 0.0, grade: float = 0.0):
    """A straight road due east at 65 mph along latitude 40."""
    n = int(km * 1000 / STEP)
    points = [(40.0, -100.0 + i * STEP / 85_390) for i in range(n + 1)]
    marks = [i * STEP for i in range(n + 1)]
    return points, marks, [Interval(STEP, 29.0, grade, temp_c, 0.0, headwind)] * n


def station(points, km, kw=350.0, name="Test"):
    lat, lon = points[int(km * 1000 / STEP)]
    return Station(lat + 0.005, lon, kw, 6, name, "Net", "Town, NE")


def plan(km, stations_at=(), start=0.8, reserve=0.1, **kw):
    points, marks, intervals = road(km, **kw)
    stations = [station(points, k) for k in stations_at]
    return trip.plan_from_intervals(points, marks, intervals, stations, start, reserve)


def test_short_trip_needs_no_stop():
    p = plan(100)
    assert p["feasible"] and p["stops"] == [] and p["confidence"] == 1.0


def test_long_trip_stops_and_respects_the_reserve():
    p = plan(700, stations_at=(100, 200, 300, 400, 500, 600))
    assert p["feasible"] and p["stops"]
    assert all(s["arrive_soc"] >= 0.1 for s in p["stops"])
    assert p["arrive_soc"] >= 0.1
    assert p["confidence"] >= 0.85


def test_no_chargers_is_reported_not_hidden():
    p = plan(700)
    assert not p["feasible"]
    assert p["confidence"] == 0


def test_cold_wind_and_hills_each_cost_energy():
    base = plan(100)["kwh"]
    assert plan(100, temp_c=-15)["kwh"] > base
    assert plan(100, headwind=6)["kwh"] > base
    assert plan(100, grade=0.01)["kwh"] > base


def test_uncertainty_band_brackets_the_estimate():
    p = plan(250)
    assert p["arrive_soc_low"] < p["arrive_soc"] < p["arrive_soc_high"]


def test_prefers_the_faster_charger():
    points, marks, intervals = road(450)
    slow, fast = station(points, 200, 100, "slow"), station(points, 260, 350, "fast")
    p = trip.plan_from_intervals(points, marks, intervals, [slow, fast], 0.8, 0.1)
    assert [s["name"] for s in p["stops"]] == ["fast"]


def test_charging_slows_down_as_the_pack_fills():
    assert trip.charge_minutes(0.6, 0.9, 350) > trip.charge_minutes(0.1, 0.4, 350)
    assert trip.charge_minutes(0.1, 0.4, 100) > trip.charge_minutes(0.1, 0.4, 350)


def test_cumulative_energy_scales_with_drag():
    _, _, intervals = road(50)
    assert (
        trip.cumulative_kwh(intervals, Unknowns(drag=1.2))[-1]
        > trip.cumulative_kwh(intervals, Unknowns())[-1]
    )


def test_charger_snapshot_is_sane():
    updated, stations = trip.load_stations()
    assert updated >= "2026"
    assert len(stations) > 5_000
    assert all(s.kw >= 100 and s.ports > 0 for s in stations)


@pytest.mark.parametrize("p,expected", [((40.01, -100.0), 1105), ((40.0, -99.99), 0)])
def test_distance_to_a_road_segment(p, expected):
    d, _ = trip.segment_distance_m(p, (40.0, -100.1), (40.0, -99.9), 0, 100)
    assert d == pytest.approx(expected, abs=5)
