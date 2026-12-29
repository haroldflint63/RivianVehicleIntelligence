import httpx
import pytest
from fastapi.testclient import TestClient

from vehicle_intel.app import RateLimiter, app
from vehicle_intel.providers import Providers

TRIP = {
    "from_lat": 40,
    "from_lon": -100,
    "from_label": "A",
    "to_lat": 41,
    "to_lon": -100,
    "to_label": "B",
}


@pytest.fixture
def client(monkeypatch):
    monkeypatch.delenv("GROQ_API_KEY", raising=False)
    app.state.limiter = RateLimiter()
    with TestClient(app) as c:
        yield c


def use_upstream(client, handler):
    client.app.state.providers = Providers(
        httpx.AsyncClient(transport=httpx.MockTransport(handler))
    )


def test_health(client):
    body = client.get("/api/health").json()
    assert body["status"] == "ok" and body["copilot_model"] is False


def test_drive_is_complete_and_cacheable(client):
    r = client.get("/api/drives/normal/1")
    series = r.json()["series"]
    assert "s-maxage" in r.headers["cache-control"]
    assert {len(v) for k, v in series.items() if k != "tires"} == {720}


@pytest.mark.parametrize(
    "path,code",
    [
        ("/api/drives/nope/1", 404),
        ("/api/drives/normal/-1", 422),
        ("/api/recalls?model=F150&year=2022", 422),
        ("/api/places?q=a", 422),
    ],
)
def test_bad_input_is_rejected(client, path, code):
    assert client.get(path).status_code == code


def test_upstream_failure_names_the_service(client):
    use_upstream(client, lambda _: httpx.Response(503))
    r = client.get("/api/trip", params=TRIP)
    assert "s-maxage" not in r.headers.get("cache-control", "")
    assert r.status_code == 502 and "Routing" in r.json()["detail"]


def test_model_year_without_recalls_is_empty_not_an_error(client):
    use_upstream(client, lambda _: httpx.Response(400))
    r = client.get("/api/recalls?model=R1S&year=2030")
    assert (r.status_code, r.json()) == (200, [])


def test_place_search_filters_by_state(client):
    rows = [
        {
            "name": "Springfield",
            "admin1": s,
            "country_code": "US",
            "latitude": 1.0,
            "longitude": 1.0,
        }
        for s in ("Illinois", "Missouri")
    ]
    use_upstream(client, lambda _: httpx.Response(200, json={"results": rows}))
    found = client.get("/api/places", params={"q": "Springfield, MO"}).json()
    assert [p["label"] for p in found] == ["Springfield, Missouri"]


def test_copilot_works_without_a_key(client):
    r = client.post("/api/copilot", json={"messages": [{"role": "user", "content": "Status?"}]})
    assert r.status_code == 200 and r.json()["model"] is None


def test_copilot_is_rate_limited(client):
    body = {"messages": [{"role": "user", "content": "Status?"}]}
    codes = [client.post("/api/copilot", json=body).status_code for _ in range(9)]
    assert codes == [200] * 8 + [429]


def test_recall_dates_are_unambiguous(client):
    row = {"NHTSACampaignNumber": "22V641000", "ReportReceivedDate": "25/08/2022"}
    use_upstream(client, lambda _: httpx.Response(200, json={"results": [row]}))
    assert client.get("/api/recalls?model=R1T&year=2022").json()[0]["date"] == "2022-08-25"
