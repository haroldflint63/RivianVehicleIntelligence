import json

import pytest
from fastapi.testclient import TestClient
from starlette.websockets import WebSocketDisconnect

from vehicle_intel import live
from vehicle_intel.app import RateLimiter, app
from vehicle_intel.live import START_AT, TRUCKS, Fleet, InjectionIn
from vehicle_intel.simulator import Fault

HEALTHY = [i for i, t in enumerate(TRUCKS) if t.scheduled is None]


@pytest.fixture
def client(monkeypatch):
    monkeypatch.delenv("GROQ_API_KEY", raising=False)
    # Fast, but slow enough that the whole session cannot run out before a message arrives.
    monkeypatch.setattr(live, "PACE_S", 0.02)
    app.state.limiter = RateLimiter()
    with TestClient(app) as c:
        yield c


def start(ws, **extra):
    ws.send_json({"type": "start", "v": 1, **extra})
    return ws.receive_json()


def until(ws, kind):
    """Reads messages up to the first one of a kind. Returns it and any frames before it."""
    frames = []
    while (m := ws.receive_json())["type"] != kind:
        if m["type"] == "frame":
            frames.append(m)
    return m, frames


def test_injected_fault_changes_nothing_before_it_starts():
    plain, broken = Fleet([]), Fleet([InjectionIn(truck=0, fault="motor_cooling", at=400)])
    assert plain.run_to(400) == broken.run_to(400)
    assert plain.run_to(700) != broken.run_to(700)


@pytest.mark.parametrize("fault", [f for f in Fault if f is not Fault.NONE])
def test_every_fault_is_found_on_every_kind_of_route(fault):
    for truck in HEALTHY[:5]:
        fleet = Fleet([])
        fleet.run_to(300)
        fleet.inject(truck, fault)
        found = [e for f in fleet.run_to(1100) for e in f["events"] if e["truck"] == truck]
        assert fault in [e["fault"] for e in found], TRUCKS[truck]
        assert {e["fault"] for e in found} <= {fault, Fault.NONE}, TRUCKS[truck]


def test_untouched_trucks_stay_quiet_for_the_whole_session():
    events = [e for f in Fleet([]).run_to(live.LIVE_SECONDS) for e in f["events"]]
    blamed = {e["truck"] for e in events if e["fault"] != Fault.NONE}
    assert blamed == {i for i, t in enumerate(TRUCKS) if t.scheduled}


def test_reconnecting_continues_exactly_where_it_stopped(client):
    with client.websocket_connect("/api/live") as ws:
        hello = start(ws)
        assert hello["t"] == START_AT and hello["history"][-1]["t"] == START_AT
        ws.send_json({"type": "inject", "truck": 0, "fault": "tire_leak"})
        injected, _ = until(ws, "injected")
        first = [ws.receive_json() for _ in range(10)]
    cut = first[-1]["t"]
    injection = {k: injected[k] for k in ("truck", "fault", "at")}

    with client.websocket_connect("/api/live") as ws:
        hello = start(ws, resume_from=cut, injections=[injection])
        assert hello["resumed"] and hello["history"] == []
        rest = [ws.receive_json() for _ in range(10)]

    unbroken = Fleet([InjectionIn(**injection)])
    unbroken.run_to(first[0]["t"] - live.FRAME_SECONDS)
    expected = json.loads(json.dumps([unbroken.step() for _ in range(20)]))
    assert first + rest == expected


def test_a_truck_carries_one_fault_at_a_time(client):
    with client.websocket_connect("/api/live") as ws:
        start(ws)
        for _ in range(2):
            ws.send_json({"type": "inject", "truck": 0, "fault": "tire_leak"})
        until(ws, "injected")
        rejected, _ = until(ws, "rejected")
    assert rejected["truck"] == 0


def test_ping_is_answered(client):
    with client.websocket_connect("/api/live") as ws:
        start(ws)
        ws.send_json({"type": "ping", "id": 7})
        assert until(ws, "pong")[0]["id"] == 7


def test_session_ends_cleanly(client):
    with client.websocket_connect("/api/live") as ws:
        start(ws, resume_from=live.LIVE_SECONDS - 10)
        _, frames = until(ws, "end")
    assert frames[-1]["t"] == live.LIVE_SECONDS


def test_hands_over_before_the_platform_cuts_the_connection(client, monkeypatch):
    monkeypatch.setattr(live, "HANDOVER_S", -1)
    with client.websocket_connect("/api/live") as ws:
        start(ws)
        assert until(ws, "handover")


@pytest.mark.parametrize("message", [
    "not json", '{"type":"start","v":99}', '{"type":"ping","id":1}',
    '{"type":"start","v":1,"resume_from":999999}', "x" * 5000,
])  # fmt: skip
def test_bad_first_message_closes_the_connection(client, message):
    with client.websocket_connect("/api/live") as ws:
        ws.send_text(message)
        with pytest.raises(WebSocketDisconnect) as closed:
            ws.receive_json()
    assert closed.value.code == 1008


def test_other_sites_cannot_connect(client):
    with (
        pytest.raises(WebSocketDisconnect),
        client.websocket_connect("/api/live", headers={"origin": "https://evil.example"}),
    ):
        pass


def test_connection_count_is_released(client):
    for _ in range(3):
        with client.websocket_connect("/api/live") as ws:
            start(ws)
    assert app.state.live_count == 0


def test_copilot_answers_about_the_selected_truck(client):
    r = client.post("/api/copilot", json={
        "messages": [{"role": "user", "content": "Status?"}],
        "truck": 0, "t": 700,
        "injections": [{"truck": 0, "fault": "tire_leak", "at": 400}],
    })  # fmt: skip
    assert "Slow leak" in r.json()["text"]
