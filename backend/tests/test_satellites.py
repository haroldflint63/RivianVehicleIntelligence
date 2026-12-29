"""Checks the orbit maths against Skyfield, and the data source against CelesTrak's rules."""

import asyncio
import math
from datetime import UTC, datetime

import httpx
import pytest

from vehicle_intel import satellites as sats
from vehicle_intel.satellites import Constellation, ConstellationSource, Observer

NOW = datetime(2026, 12, 28, 18, tzinfo=UTC).timestamp()
PLACES = {"Los Angeles": (34.05, -118.24), "Anchorage": (61.2, -149.9), "Quito": (-0.18, -78.47)}
KUIPER = sats.snapshot()
USABLE = [s for s in KUIPER if s.at_operating_altitude]


@pytest.fixture(scope="module")
def skyfield():
    api = pytest.importorskip("skyfield.api")
    return api, api.load.timescale(builtin=True)


def test_positions_match_skyfield(skyfield):
    api, ts = skyfield
    for sat in KUIPER[::45]:
        theirs = api.EarthSatellite.from_omm(ts, sat.elements)
        for ahead in (0, 5_000, 40_000):
            t = NOW + ahead
            at = theirs.at(ts.from_datetime(datetime.fromtimestamp(t, UTC)))
            sub = api.wgs84.geographic_position_of(at)
            ours = sats.position(sat, t)
            lat, lon, alt = sats.ground_point(ours)
            assert lat == pytest.approx(sub.latitude.degrees, abs=0.02)
            assert (lon - sub.longitude.degrees + 180) % 360 - 180 == pytest.approx(0, abs=0.02)
            assert alt == pytest.approx(sub.elevation.km, abs=0.5)
            assert sats.speed_km_s(sat, t) == pytest.approx(at.speed().km_per_s, abs=0.01)


@pytest.mark.parametrize("place", PLACES)
def test_direction_and_distance_match_skyfield(skyfield, place):
    api, ts = skyfield
    lat, lon = PLACES[place]
    when = ts.from_datetime(datetime.fromtimestamp(NOW, UTC))
    here, theirs = Observer(lat, lon, 100), api.wgs84.latlon(lat, lon, 100)
    for sat in KUIPER[::20]:
        el, az, dist = (
            (api.EarthSatellite.from_omm(ts, sat.elements) - theirs).at(when).altaz()
        )  # fmt: skip
        look = here.look(sats.position(sat, NOW))
        assert look.elevation == pytest.approx(el.degrees, abs=0.05)
        assert (look.azimuth - az.degrees + 180) % 360 - 180 == pytest.approx(0, abs=0.2)
        assert look.range_km == pytest.approx(dist.km, abs=2)


def test_passes_match_skyfield(skyfield):
    api, ts = skyfield
    lat, lon = PLACES["Los Angeles"]
    end = NOW + 6 * 3600
    some = USABLE[::12]
    ours = sats.passes(some, Observer(lat, lon), NOW, end, 25)
    t0, t1 = (ts.from_datetime(datetime.fromtimestamp(t, UTC)) for t in (NOW, end))
    theirs = []
    for sat in some:
        times, kinds = api.EarthSatellite.from_omm(ts, sat.elements).find_events(
            api.wgs84.latlon(lat, lon), t0, t1, altitude_degrees=25
        )
        theirs += [
            (sat.name, t.utc_datetime().timestamp())
            for t, kind in zip(times, kinds, strict=True)
            if kind == 0
        ]
    rises = [(p.satellite.name, p.rise) for p in ours if not p.starts_before]
    assert len(rises) == len(theirs) > 5
    for (name, t), (their_name, their_t) in zip(
        rises, sorted(theirs, key=lambda x: x[1]), strict=True
    ):
        assert name == their_name
        assert t == pytest.approx(their_t, abs=2)


@pytest.mark.parametrize("place", PLACES)
def test_skipping_ahead_misses_nothing(place):
    """The fast search must agree with looking at every satellite at regular times."""
    here = Observer(*PLACES[place])
    found = sats.passes(USABLE, here, NOW, NOW + 3600, 25)
    for t in range(0, 3600, 97):
        up = {p.satellite.name for p in found if p.rise <= NOW + t <= p.set}
        assert up == {s.name for s, _, _ in sats.in_view(USABLE, here, NOW + t, 25)}


def test_gaps_are_exactly_when_nothing_is_up():
    here = Observer(*PLACES["Los Angeles"])
    found = sats.passes(USABLE, here, NOW, NOW + 7200, 45)
    empty = sats.gaps(found, NOW, NOW + 7200)
    assert empty
    for a, b in empty:
        assert not sats.in_view(USABLE, here, (a + b) / 2, 45)
    # A higher limit can only make coverage worse.
    lower = sats.gaps(sats.passes(USABLE, here, NOW, NOW + 7200, 25), NOW, NOW + 7200)
    assert sum(b - a for a, b in lower) < sum(b - a for a, b in empty)


def test_outlook_describes_one_place():
    got = sats.outlook(Constellation(KUIPER, "snapshot", NOW), 34.05, -118.24, NOW, 2, 25)
    assert got["tracked"] == 451 and got["at_operating_altitude"] < 451
    assert 0 < got["covered_share"] <= 1
    for sat in got["in_view"]:
        assert sat["elevation"] >= 25 and 560 < sat["altitude_km"] < 660
        assert sat["range_km"] >= sat["altitude_km"] - 5
        assert 7 < sat["speed_km_s"] < 8


# --- the data source -------------------------------------------------------------------------


class Clock:
    now = NOW

    def __call__(self):
        return self.now


def source(tmp_path, handler, clock, **extra):
    client = httpx.AsyncClient(transport=httpx.MockTransport(handler))
    return ConstellationSource(client, cache_file=tmp_path / "k.csv", clock=clock, **extra)


def test_each_update_is_downloaded_once(tmp_path):
    calls, clock = [], Clock()

    def handler(request):
        calls.append(request.url)
        return httpx.Response(200, text=sats.SNAPSHOT.read_text())

    src = source(tmp_path, handler, clock)

    async def run():
        assert (await src.get()).source == "live"
        assert (await src.get()).source == "cached"
        clock.now += sats.REFRESH_S + 1
        assert (await src.get()).source == "live"

    asyncio.run(run())
    assert len(calls) == 2
    assert calls[0].host == "celestrak.org" and calls[0].params["GROUP"] == "kuiper"


@pytest.mark.parametrize(
    "reply",
    [httpx.Response(403), httpx.Response(500), httpx.Response(200, text="No GP data found")],
)
def test_falls_back_and_does_not_retry(tmp_path, reply):
    calls = []

    def handler(request):
        calls.append(1)
        return reply

    src = source(tmp_path, handler, Clock())

    async def run():
        for _ in range(3):
            got = await src.get()
            assert got.source == "snapshot" and len(got.satellites) == 451

    asyncio.run(run())
    assert len(calls) == 1


def test_old_live_data_beats_the_snapshot(tmp_path):
    replies, clock = [httpx.Response(200, text=sats.SNAPSHOT.read_text())], Clock()
    src = source(tmp_path, lambda _: replies.pop() if replies else httpx.Response(503), clock)

    async def run():
        first = await src.get()
        clock.now += sats.REFRESH_S * 3
        later = await src.get()
        assert later.source == "cached" and later.fetched_at == first.fetched_at

    asyncio.run(run())


def test_instances_read_the_shared_copy(tmp_path):
    hosts = []

    def handler(request):
        hosts.append(request.url.host)
        body = sats.elements_payload(Constellation(KUIPER, "live", NOW), NOW)
        return httpx.Response(200, text=body)

    src = source(tmp_path, handler, Clock(), mirror="site.example")
    assert len(asyncio.run(src.get()).satellites) == 451
    assert hosts == ["site.example"]


def test_old_elements_are_marked():
    group = Constellation(KUIPER, "snapshot", NOW)
    assert group.freshness(NOW)["quality"] == "good"
    assert group.freshness(NOW + 30 * 86400)["quality"] == "stale"


def test_range_overhead_is_the_altitude():
    look = Observer(0, 0).look((sats.EARTH_KM + 600, 0.0, 0.0))
    assert look.elevation == pytest.approx(90, abs=1e-3)
    assert look.range_km == pytest.approx(600, abs=1e-6)
    assert not math.isnan(look.azimuth)
