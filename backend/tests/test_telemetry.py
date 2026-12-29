import io

import pytest
from pypdf import PdfReader

from vehicle_intel.drive import run_drive
from vehicle_intel.reliability import groups_for, search, summarise
from vehicle_intel.report import build_report
from vehicle_intel.telemetry import (
    ChartError,
    ChartSpec,
    TelemetryFileError,
    build_chart,
    correlation,
    energy_use,
    from_csv,
    to_csv,
)


@pytest.mark.parametrize("scenario", ["cooling_failure", "tire_leak", "battery_wear", "normal"])
def test_exported_drive_gives_the_same_alerts_when_imported(scenario):
    d = run_drive(scenario, 11)
    back = from_csv(to_csv(d))
    assert [(e.t, e.code) for e in back.events] == [(e.t, e.code) for e in d.events]


@pytest.mark.parametrize(
    "edit,message",
    [
        (lambda s: s.replace("motor_f", "engine"), "missing these columns: motor_f"),
        (lambda s: "\n".join(s.splitlines()[:50]), "at least 240 seconds"),
        (lambda s: s.replace("\n5,", "\n5,x", 1), "Row 7: speed_mph is not a number"),
        (lambda s: s.replace("\n5,", "\n5,nan,", 1), "should be between"),
        (lambda s: s + "\n".join(s.splitlines()[1:] * 5), "more than 3,600 rows"),
        (lambda s: "", "missing these columns"),
    ],
)
def test_bad_files_say_what_is_wrong(edit, message):
    with pytest.raises(TelemetryFileError, match=message):
        from_csv(edit(to_csv(run_drive("normal", 1))))


def chart(t=600, **spec):
    return build_chart(ChartSpec(**spec), run_drive("cooling_failure", 51), t, run_drive)


def test_line_chart_shows_only_the_past():
    c = chart(t=300, kind="line", signals=["motor_temp", "motor_expected"], last_minutes=2)
    assert c["x"][0] == 180 and c["x"][-1] <= 300
    assert len(c["series"]["motor_temp"]) == len(c["x"])
    assert c["events"] == []
    assert chart(t=600, kind="line", signals=["motor_temp"])["events"][0]["t"] == 438


def test_other_charts():
    assert sum(chart(kind="histogram", signals=["speed"])["counts"]) == 601
    m = chart(kind="correlation", signals=["speed", "power", "voltage"])["matrix"]
    assert m[0][0] == 1.0 and m[1][2] == m[2][1] and m[1][2] < -0.5
    assert len(chart(kind="scatter", signals=["speed", "power"])["points"]) > 300
    bars = chart(kind="compare_drives", drives=["city", "highway"])["bars"]
    assert bars[0]["value"] < bars[1]["value"]  # drag makes highway driving cost more


def test_charts_that_cannot_be_drawn_say_why():
    with pytest.raises(ChartError, match="at least 2 readings"):
        chart(kind="scatter", signals=["speed"])
    with pytest.raises(ChartError, match="two drives"):
        chart(kind="compare_drives", drives=["city", "nope"])
    with pytest.raises(ChartError, match="not enough data"):
        chart(t=3, kind="line", signals=["speed"])
    with pytest.raises(ValueError):
        ChartSpec(kind="line", signals=["__import__('os')"])


def test_correlation_of_a_constant_is_undefined():
    assert correlation([1, 1, 1], [1, 2, 3]) is None
    assert correlation([1, 2, 3], [2, 4, 6]) == 1.0


def test_energy_use_is_plausible():
    assert 300 < energy_use(run_drive("normal", 1)) < 600


def test_complaints_are_grouped_and_searchable():
    rows = [
        {"components": "SUSPENSION,STEERING", "summary": "Ball joint noise", "filed": "2025-03-01"},
        {"components": "ELECTRICAL SYSTEM", "summary": "Screen went dark", "filed": "2025-03-09"},
    ]
    for r in rows:
        r |= {"groups": groups_for(r["components"]), "crash": False, "fire": False, "injuries": 0}
    s = summarise(rows)
    assert s["total"] == 2 and s["by_month"] == [{"month": "2025-03", "count": 2}]
    assert groups_for("SOMETHING NEW") == ["Other"]
    assert search(rows, "ball JOINT") == rows[:1] and search(rows, "ball screen") == []


@pytest.mark.parametrize(
    "scenario,t", [("cooling_failure", 700), ("normal", 60), ("multi_fault", 719)]
)
def test_pdf_report_states_the_facts(scenario, t):
    d = run_drive(scenario, 46 if scenario == "multi_fault" else 51)
    text = "".join(
        p.extract_text() for p in PdfReader(io.BytesIO(build_report(d, t, run_drive))).pages
    )
    assert "Vehicle health report" in text and "simulator, not a real vehicle" in text
    for e in d.events:
        assert (e.title in text) == (e.t <= t)
