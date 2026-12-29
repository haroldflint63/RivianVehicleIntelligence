"""Delivery protocol, connection manager, missions, outage model and their routes."""

import json
import random
from itertools import pairwise

import pytest
from fastapi.testclient import TestClient

from vehicle_intel import mission as missions
from vehicle_intel.app import RateLimiter, app
from vehicle_intel.delivery import Backoff, Inbox, Outbox, Priority, Shadow, VersionConflictError
from vehicle_intel.mission import (
    MISSIONS,
    build_world,
    fleet_network,
    play,
    run_fleet,
    run_network,
    summarise,
)
from vehicle_intel.network import (
    DOWN,
    ConnectionManager,
    NetworkFault,
    Policy,
    Sample,
    SignalHistory,
    registered,
    score,
    straight_line_seconds,
)
from vehicle_intel.outage import cellular_risk, outage_report
from vehicle_intel.simulator import Fault

GOOD = Sample(True, 0.9, 40, 5, 0.004, 40)
POOR = Sample(True, 0.25, 160, 40, 0.10, 4)
SPACE = Sample(True, 0.8, 32, 7, 0.006, 60)


def links(lte=DOWN, satellite=DOWN, nr=DOWN):
    return {"5g": nr, "lte": lte, "wifi": DOWN, "satellite": satellite}


# --- delivery --------------------------------------------------------------------------------


def test_alerts_overtake_telemetry():
    box = Outbox("a")
    for _ in range(5):
        box.add(0, Priority.ROUTINE, "telemetry", {})
    alert = box.add(0, Priority.CRITICAL, "alert", {})
    assert [m.seq for m in box.due(0, 3)] == [alert.seq, 1, 2]


def test_full_storage_drops_old_telemetry_and_keeps_alerts():
    box = Outbox("a", capacity=10)
    alert = box.add(0, Priority.CRITICAL, "alert", {})
    for _ in range(30):
        box.add(0, Priority.ROUTINE, "telemetry", {})
    kept = [m.seq for m in box.due(0, 99)]
    assert len(box) == 10 and box.dropped == 21
    assert kept[0] == alert.seq and kept[-1] == 31


def test_unanswered_messages_are_sent_again_less_and_less_often():
    box = Outbox("a", ack_timeout=2, max_wait=16)
    box.add(0, Priority.ROUTINE, "telemetry", {})
    sent = [t for t in range(100) if box.due(t, 1)]
    assert [b - a for a, b in pairwise(sent)][:5] == [2, 4, 8, 16, 16]
    box.reconnected()
    assert box.due(100, 1)
    box.ack([1])
    assert len(box) == 0 and box.oldest == 2


def test_backoff_doubles_to_a_limit_with_jitter():
    waits = Backoff(random.Random(1), 1, 30)
    got = [waits.next() for _ in range(9)]
    for i, w in enumerate(got):
        full = min(30, 2**i)
        assert full / 2 <= w <= full
    waits.reset()
    assert waits.next() <= 1


def test_inbox_handles_repeats_disorder_and_drops():
    box = Inbox()
    assert [box.accept(s, 1) for s in (1, 3, 3, 2, 1)] == [True, True, False, True, False]
    assert (box.through, box.duplicates, box.out_of_order, box.missing) == (3, 2, 1, 0)
    box.accept(6, 1)
    assert box.missing == 2  # 4 and 5 are on their way
    box.accept(7, 5)  # the sender no longer holds 4, so it will never come
    assert (box.lost, box.missing, box.through) == (1, 1, 4)


@pytest.mark.parametrize("seed", range(5))
def test_a_terrible_link_still_delivers_everything_once(seed):
    rng = random.Random(seed)
    out, inbox, got = Outbox("a"), Inbox(), []
    for t in range(3000):
        if t < 300:
            out.add(t, Priority.ROUTINE, "telemetry", {})
        batch = [m for m in out.due(t, 20) if rng.random() > 0.4]
        rng.shuffle(batch)
        for m in batch:
            if inbox.accept(m.seq, out.oldest):
                got.append(m.seq)
            if rng.random() > 0.4:
                out.ack([m.seq])
        if t > 300 and not len(out):
            break
    assert sorted(got) == list(range(1, 301))
    assert inbox.duplicates > 0 and inbox.lost == inbox.missing == 0


def test_shadow_follows_the_documented_rules():
    s = Shadow()
    s.update({"state": {"desired": {"a": {"b": 1, "c": 2}}, "reported": {"a": {"b": 1}}}}, 1)
    assert s.delta == {"a": {"c": 2}} and s.document()["state"]["delta"] == s.delta
    s.update({"state": {"reported": {"a": {"c": 2}}}, "version": 1}, 2)
    assert s.delta == {} and s.version == 2
    s.update({"state": {"desired": {"a": {"b": None}}}}, 3)
    assert s.desired == {"a": {"c": 2}}
    with pytest.raises(VersionConflictError):
        s.update({"state": {"reported": {}}, "version": 1}, 4)
    with pytest.raises(ValueError):
        s.update({"state": {"reported": 3}}, 4)
    s.update({"state": {"desired": None}}, 5)
    assert s.desired == {}


# --- choosing a link -------------------------------------------------------------------------


def run(manager, steps, risk=0.0, start=0):
    out = []
    for i, s in enumerate(steps):
        out += [(start + i, d) for d in manager.step(start + i, s, risk)]
    return out


def test_a_short_dip_does_not_cause_a_switch():
    m = ConnectionManager(Policy(), warm=True, _warm_from=-100)
    steps = [links(GOOD, SPACE)] * 30 + [links(POOR, SPACE)] * 3 + [links(GOOD, SPACE)] * 30
    assert [d.new for _, d in run(m, steps) if d.kind == "switch"] == ["lte"]


def test_a_lasting_drop_moves_without_a_gap():
    m = ConnectionManager(Policy(), warm=True, _warm_from=-100)
    got = run(m, [links(GOOD, SPACE)] * 30 + [links(POOR, SPACE)] * 30)
    assert [(d.new, d.gap_s) for _, d in got] == [("lte", 0.0), ("satellite", 0.0)]


def test_two_equal_links_do_not_flap():
    rng, m = random.Random(3), ConnectionManager(Policy())
    noisy = [
        links(
            Sample(True, 0.7 + rng.gauss(0, 0.05), 50 + rng.gauss(0, 10), 8, 0.005, 40),
            nr=Sample(True, 0.7 + rng.gauss(0, 0.05), 50 + rng.gauss(0, 10), 8, 0.005, 40),
        )
        for _ in range(600)
    ]
    assert len(run(m, noisy)) <= 2


def test_warning_shortens_the_gap_when_cellular_dies():
    gaps = {}
    for warned in (False, True):
        m = ConnectionManager(Policy(margin=9))
        run(m, [links(GOOD, SPACE)] * 10)
        run(m, [links(GOOD, SPACE)] * 20, 0.9 if warned else 0.0, 10)
        got = run(m, [links(satellite=SPACE)] * 30, None, 30)
        gaps[warned] = next(d.gap_s for _, d in got if d.new == "satellite")
    assert gaps[True] < 5 < 14 < gaps[False]


def test_no_link_at_all_is_reported_once():
    m = ConnectionManager(Policy())
    got = run(m, [links(GOOD)] * 5 + [links()] * 50 + [links(GOOD)] * 5, None)
    assert [d.kind for _, d in got] == ["switch", "lost", "switch"]


def test_weights_change_the_choice():
    thrifty = Policy(latency=0, reliability=0, bandwidth=0, energy=1, quality=0)
    assert score("lte", POOR, thrifty) > score("satellite", SPACE, thrifty)
    assert score("lte", POOR, Policy()) < score("satellite", SPACE, Policy())
    assert score("lte", DOWN, Policy()) == 0


def test_a_modem_needs_a_better_signal_to_return():
    assert registered([0.5, 0.1, 0.17, 0.17] + [0.3] * 6)[1:8] == [0, 0, 0, 0, 0, 0, 0]
    assert registered([0.5, 0.1] + [0.3] * 6)[-1] == 0.3


# --- the outage model ------------------------------------------------------------------------


def test_risk_rises_as_the_signal_falls():
    def after(signals):
        h = SignalHistory()
        for s in signals:
            x = h.update(links(Sample(True, s, 60, 10, 0.01, 20)))
        return x

    steady = after([0.8] * 60)
    falling = after([0.8 - 0.01 * i for i in range(60)])
    assert cellular_risk(steady) < 0.15 < 0.5 < cellular_risk(falling)
    assert straight_line_seconds(falling) < 60 < straight_line_seconds(steady)
    assert SignalHistory().update(links()) is None


def test_published_model_results():
    """Fails if someone retrains a worse model, or one no better than the simple rules."""
    r = outage_report()
    ours = r["models"]["XGBoost"]
    for rule in ("Signal is weak", "Straight-line trend"):
        assert ours["pr_auc"] > r["models"][rule]["pr_auc"] + 0.05
        assert ours["median_lead_s"] > r["models"][rule]["median_lead_s"]
    assert ours["false_warnings_per_hour"] <= 2.5
    assert r["in_app"]["outages_announced"] / r["in_app"]["outages"] > 0.9
    for b in r["reliability"]:
        assert abs(b["predicted"] - b["observed"]) < 0.08


# --- missions --------------------------------------------------------------------------------


@pytest.mark.parametrize("name", MISSIONS)
def test_missions_replay_identically_and_lose_nothing(name):
    m = MISSIONS[name]
    a = play(m, m.seed)
    assert json.dumps(a) == json.dumps(play(m, m.seed))
    r = a["result"]
    assert r["dropped"] == 0
    assert r["critical_delivered"] == r["critical_created"]
    assert r["delivered"] + r["waiting_at_end"] >= r["created"]
    assert all(0 <= e["t"] <= m.seconds for e in a["events"])
    assert {len(v) for v in a["series"].values()} == {m.seconds}


def test_the_demo_tells_its_whole_story_in_order():
    events = play(MISSIONS["demo"], MISSIONS["demo"].seed)["events"]

    def at(kind, words=""):
        return next(e["t"] for e in events if e["kind"] == kind and words in e["title"])

    order = [
        at("prediction", "Cellular loss"), at("failover", "to LEO satellite"),
        at("fault", "coolant"), at("prediction", "Motor cooling"), at("outage"),
        at("detection", "Motor cooling"), at("recovery", "Back online"), at("sync", "Stored alert"),
    ]  # fmt: skip
    assert order == sorted(order)


def test_the_managed_connection_beats_the_simple_ones():
    r = play(MISSIONS["demo"], MISSIONS["demo"].seed)
    offline = {c["id"]: c["offline_s"] for c in r["comparison"]}
    assert offline["predictive"] < offline["reactive"] < offline["cellular"]


def test_gps_loss_reaches_the_shadow():
    m = missions.custom("broker", [NetworkFault("gps_loss", 500, 100)], None, 25, 0)
    result = run_network(build_world(m, 1), Policy())
    assert result.shadow.reported["gps"] is False
    assert summarise(result)["delivered"] > 0


def test_battery_overheating_is_caught():
    m = missions.custom("broker", [], missions.VehicleFault(Fault.PACK_HEAT, 100), 25, 0)
    found = [e for e in build_world(m, 1).events if e.fault is Fault.PACK_HEAT]
    assert found and 100 < found[0].t < 260


# --- routes ----------------------------------------------------------------------------------


@pytest.fixture
def client(monkeypatch):
    monkeypatch.delenv("GROQ_API_KEY", raising=False)
    app.state.limiter = RateLimiter()
    with TestClient(app) as c:
        # Tests never go to CelesTrak: its rules allow one download per update.
        app.state.constellation._not_before = float("inf")
        app.state.constellation._from_file = lambda now: None
        yield c


def test_satellite_routes(client):
    r = client.get("/api/satellites/elements")
    assert r.json()["freshness"]["source"] == "snapshot"
    assert r.json()["csv"].count("\n") == 452 and "s-maxage=600" in r.headers["cache-control"]
    o = client.get("/api/satellites/outlook", params={"lat": 34, "lon": -118, "hours": 1}).json()
    assert o["passes"] and o["freshness"]["provider"] == "CelesTrak"
    bad = {"lat": 34, "lon": -118, "hours": 100}
    assert client.get("/api/satellites/outlook", params=bad).status_code == 422


def test_mission_routes(client):
    listed = client.get("/api/missions").json()
    assert len(listed["missions"]) == 7 and len(listed["network_faults"]) == 7
    r = client.get("/api/missions/mountain/3")
    assert r.status_code == 200 and "s-maxage" in r.headers["cache-control"]
    assert client.get("/api/missions/nope/3").status_code == 404
    body = {
        "base": "broker", "seed": 5,
        "network_faults": [{"kind": "packet_loss", "at": 50, "duration": 60}],
        "vehicle_fault": {"fault": "tire_leak", "at": 60},
        "policy": {"energy": 1, "predictive": False},
    }  # fmt: skip
    r = client.post("/api/missions/run", json=body)
    assert r.status_code == 200 and r.json()["policy"]["energy"] == 1
    body["network_faults"] = body["network_faults"] * 9
    assert client.post("/api/missions/run", json=body).status_code == 422
    assert client.post("/api/missions/run", json={"base": "x"}).status_code == 404


def test_saved_fleet_runs_match_the_code():
    """Fails after a change to the network code until scripts/fleet_runs.py is run again."""
    assert fleet_network("broker") == json.loads(json.dumps(run_fleet("broker")))


def test_saved_orbits_are_the_ones_missions_use(client):
    r = client.get("/api/satellites/elements", params={"saved": True}).json()
    assert r["freshness"]["source"] == "snapshot"
    assert "KUIPER" in r["csv"]


def test_fleet_and_report_routes(client):
    f = client.get("/api/fleet/network", params={"event": "broker"}).json()
    assert len(f["trucks"]) == 12
    during = 240 // f["step_s"]
    assert not any(t["connected"][during] for t in f["trucks"])
    assert client.get("/api/fleet/network", params={"event": "x"}).status_code == 404
    r = client.get("/api/connectivity/report").json()
    assert r["policies"]["drives"] == 280 and r["outage_model"]["in_app"]
