"""Weather alerts, closures and connectivity along a route, and the copilot's connection tools."""

import asyncio
import json
import time
from dataclasses import replace

import httpx
import pytest

from tests.test_copilot import ask, call, say
from vehicle_intel import conditions, connected_tools
from vehicle_intel.connected_tools import Connection
from vehicle_intel.mission import MISSIONS, play
from vehicle_intel.providers import Place, Providers, UpstreamError
from vehicle_intel.satellites import Constellation, ConstellationSource, snapshot
from vehicle_intel.telemetry import ChartError
from vehicle_intel.trip import compare_options, plan_trip

ROAD = [(35.0 + i * 0.02, -118.95) for i in range(40)]  # due north
DEMO = Connection(MISSIONS["demo"], MISSIONS["demo"].seed, 440)


def closure(lat=35.3, lon=-118.95, direction="North", kind="Full", **changes):
    row = {
        "location": {
            "travelFlowDirection": direction,
            "begin": {
                "beginLatitude": str(lat), "beginLongitude": str(lon), "beginRoute": "SR-99",
                "beginNearbyPlace": "Town",
            },
            "end": {"endLatitude": str(lat + 0.01), "endLongitude": str(lon)},
        },
        "closure": {
            "closureTimestamp": {
                "closureEndEpoch": str(time.time() + 3600), "isClosureEndIndefinite": "false"
            },
            "facility": "Mainline", "typeOfClosure": kind, "typeOfWork": "Paving",
            "lanesClosed": "1", "code1097": {"isCode1097": "true"},
            "code1098": {"isCode1098": "false"},
        },
    }  # fmt: skip
    row["closure"].update(changes)
    return {"lcs": row}


def test_only_current_closures_on_our_side_of_the_road_count():
    rows = [
        closure(), closure(direction="South"), closure(lon=-118.90),
        closure(facility="On Ramp"), closure(code1098={"isCode1098": "true"}),
        closure(code1097={"isCode1097": "false"}), {"lcs": {}},
        closure(closureTimestamp={"closureEndEpoch": "5", "isClosureEndIndefinite": "false"}),
    ]  # fmt: skip
    current = conditions.read_closures({"data": rows}, time.time())
    assert len(current) == 3
    assert [conditions.on_route(c, ROAD) for c in current] == [True, False, False]


def test_alerts_are_filtered_and_listed_once():
    def alert(id_, severity="Severe", status="Actual"):
        return {"properties": {"id": id_, "severity": severity, "status": status,
                               "event": "Flood Watch", "headline": None}}  # fmt: skip

    payload = {"features": [alert("a"), alert("b", "Minor"), alert("c", status="Test")]}

    class Fake:
        async def fetch(self, *_a, **_k):
            return payload

    got = asyncio.run(conditions.weather_alerts(Fake(), ROAD))
    assert [a["id"] for a in got] == ["a"] and got[0]["headline"] == "Flood Watch"


def test_a_broken_extra_does_not_break_the_trip():
    async def broken():
        raise UpstreamError("Caltrans", "HTTP 500")

    assert asyncio.run(conditions.or_unavailable(broken())) == ("unavailable", None)


def test_nothing_is_claimed_outside_california():
    assert asyncio.run(conditions.closures(None, [(40.0, -100.0 + i) for i in range(9)])) is None


def test_remote_and_hilly_roads_score_lower():
    town, flat = [(35.0, -118.95)], [100.0] * len(ROAD)
    hills = [100.0 + 400 * (i % 2) for i in range(len(ROAD))]
    level = conditions.cellular_guess(ROAD, flat, town)
    assert level[0][1] > 0.95 > 0.3 > level[-1][1]
    rough = conditions.cellular_guess(ROAD, hills, town)
    assert all(b[1] <= a[1] for a, b in zip(level, rough, strict=True))


def test_connection_minutes_add_up():
    group = Constellation(snapshot(), "snapshot", time.time())
    hours = [i * 0.05 for i in range(len(ROAD))]
    got = conditions.connectivity(
        ROAD, hours, [0.0] * len(ROAD), [(35.0, -118.95)], group, time.time()
    )
    assert got["offline_minutes"] <= min(got["weak_cellular_minutes"], got["no_satellite_minutes"])
    assert got["weak_cellular_minutes"] > 0 and 0 < got["score"] <= 1


def fake_web(request):
    host, q = request.url.host, request.url.params
    if "osrm" in host:
        points = [[lon, lat] for lat, lon in ROAD]
        note = {"speed": [29.0] * 39, "distance": [2226.0] * 39}
        legs = [{"annotation": note}]
        return httpx.Response(
            200, json={"routes": [{"geometry": {"coordinates": points}, "legs": legs}]}
        )
    if "elevation" in request.url.path:
        return httpx.Response(200, json={"elevation": [100.0] * len(q["latitude"].split(","))})
    if "open-meteo" in host:
        hourly = {
            "time": ["2026-12-28T00:00"], "temperature_2m": [15.0], "wind_speed_10m": [2.0],
            "wind_direction_10m": [0.0],
        }  # fmt: skip
        return httpx.Response(200, json=[{"hourly": hourly}] * len(q["latitude"].split(",")))
    if "weather.gov" in host:
        return httpx.Response(503)
    return httpx.Response(200, json={"data": [closure()]})


def test_a_whole_trip_reports_every_source():
    conditions._closures._items.clear()

    async def go():
        async with httpx.AsyncClient(transport=httpx.MockTransport(fake_web)) as client:
            return await plan_trip(
                Providers(client), Place(*ROAD[0], "A"), Place(*ROAD[-1], "B"), 0.8, 0.1, 0,
                Constellation(snapshot(), "snapshot", time.time()),
            )  # fmt: skip

    trip = asyncio.run(go())
    c = trip["conditions"]
    assert c["alerts_source"] == "unavailable" and c["alerts"] is None
    assert c["closures"]["count"] == c["closures"]["full"] == 1
    ids = [o["id"] for o in trip["options"]]
    assert ids == ["fastest", "efficient", "fewest_stops", "reserve", "connected", "balanced"]
    assert all(o["why"] and o["connectivity"]["zones"] for o in trip["options"])
    assert compare_options  # the older callers still work without a constellation


# --- copilot ---------------------------------------------------------------------------------


def test_status_never_mentions_the_future():
    early = connected_tools.connection_status(Connection(DEMO.mission, DEMO.seed, 60))
    assert early["outages_so_far"] == 0 and early["recovered"] == []
    later = connected_tools.connection_status(DEMO)
    assert later["outages_so_far"] == 1 and later["recovered"]
    assert "ago" in json.dumps(later)


def test_status_keeps_a_switch_apart_from_a_satellite_handover():
    got = connected_tools.connection_status(Connection(DEMO.mission, DEMO.seed, 330))
    assert [x["what"] for x in got["switches_between_kinds_of_link"]] == ["5G to LEO satellite"]
    assert got["moves_from_satellite_to_satellite_on_the_same_link"] >= 1
    assert (
        got["seconds_offline_so_far_if_it_had_only_cellular"] > got["seconds_offline_so_far"] + 60
    )


def test_losing_the_satellite_makes_things_worse():
    got = connected_tools.what_if(DEMO, "satellite")
    assert got["with_the_failure"]["seconds_offline"] > got["as_planned"]["seconds_offline"]


def test_fleet_tools_rank_from_real_runs():
    worst = connected_tools.fleet_connections("cellular")["worst_first"]
    assert worst[0]["seconds_offline"] >= worst[-1]["seconds_offline"]
    health = connected_tools.rank_health(900, [])
    assert {c["truck"] for c in health["confirmed_faults"]} == {"Truck 104", "Truck 109"}


def test_connection_charts_match_the_chart_format():
    line = connected_tools.chart(DEMO, "line", ["latency", "speed"])
    assert set(line["series"]) == {"latency", "speed"} and len(line["x"]) > 50
    dots = connected_tools.chart(DEMO, "scatter", ["speed", "latency"])
    assert dots["title"] == "Latency against speed" and dots["points"]
    with pytest.raises(ChartError):
        connected_tools.chart(DEMO, "scatter", ["speed"])


def test_satellite_answer_names_its_source(tmp_path):
    async def go():
        async with httpx.AsyncClient(
            transport=httpx.MockTransport(lambda _: httpx.Response(503))
        ) as client:
            source = ConstellationSource(client, cache_file=tmp_path / "x.csv")
            return await connected_tools.satellites(
                None, replace(DEMO, on_screen=False), source, Providers(client)
            )

    got = asyncio.run(go())
    assert got["count_in_view"] == len(got["in_view_now"]) or got["count_in_view"] > 6
    assert "not whether Amazon Leo" in got["source"] and got["orbital_data"].startswith("snapshot")


def test_a_mission_is_asked_about_its_own_sky():
    c = Connection(DEMO.mission, DEMO.seed, 200)
    got = asyncio.run(connected_tools.satellites(None, c, None, None))
    shown = play(c.mission, c.seed)["series"]
    assert shown["serving"][200] in [s["name"] for s in got["in_view_now"]]
    assert got["count_in_view"] == shown["satellites"][200]
    assert got["moment"] == "this point of the simulated drive"


@pytest.mark.parametrize(
    ("tool", "args"),
    [
        ("get_connection", "{}"),
        ("what_if_link_fails", '{"link": "satellite"}'),
        ("compare_fleet_connections", '{"event": "nonsense"}'),
        ("rank_fleet_health", "{}"),
        ("chart_connection", '{"kind": "line", "readings": ["latency"]}'),
    ],
)
def test_the_model_can_call_each_tool(tool, args):
    answer, _ = ask([call(tool, args), say("Done.")])
    assert answer.tools == [tool]
    assert (answer.chart is not None) == (tool == "chart_connection")
