"""Clients for the free public APIs. None of these need a key.

Every failure becomes an UpstreamError naming the service, so the API can say what broke
instead of returning made-up data.
"""

import asyncio
import time
from collections import OrderedDict
from dataclasses import dataclass
from datetime import UTC, datetime
from typing import Any

import httpx

from .reliability import groups_for


class UpstreamError(Exception):
    def __init__(self, service: str, reason: str) -> None:
        super().__init__(f"{service}: {reason}")
        self.service = service


class NotFoundError(Exception):
    """The upstream service answered, but has nothing for this input."""


class TtlCache:
    def __init__(self, ttl_s: float, size: int = 256) -> None:
        self._ttl, self._size = ttl_s, size
        self._items: OrderedDict[str, tuple[float, Any]] = OrderedDict()

    def get(self, key: str) -> Any | None:
        hit = self._items.get(key)
        if hit is None or time.monotonic() - hit[0] > self._ttl:
            return None
        return hit[1]

    def put(self, key: str, value: Any) -> None:
        self._items[key] = (time.monotonic(), value)
        self._items.move_to_end(key)
        while len(self._items) > self._size:
            self._items.popitem(last=False)


@dataclass(frozen=True)
class Place:
    lat: float
    lon: float
    label: str


@dataclass(frozen=True)
class Route:
    points: list[tuple[float, float]]  # lat, lon
    speeds_mps: list[float]  # one per gap between points
    distances_m: list[float]


@dataclass(frozen=True)
class Weather:
    temp_c: float
    wind_mps: float
    wind_from_deg: float


STATE_NAMES = {
    "AL": "Alabama",
    "AK": "Alaska",
    "AZ": "Arizona",
    "AR": "Arkansas",
    "CA": "California",
    "CO": "Colorado",
    "CT": "Connecticut",
    "DE": "Delaware",
    "FL": "Florida",
    "GA": "Georgia",
    "HI": "Hawaii",
    "ID": "Idaho",
    "IL": "Illinois",
    "IN": "Indiana",
    "IA": "Iowa",
    "KS": "Kansas",
    "KY": "Kentucky",
    "LA": "Louisiana",
    "ME": "Maine",
    "MD": "Maryland",
    "MA": "Massachusetts",
    "MI": "Michigan",
    "MN": "Minnesota",
    "MS": "Mississippi",
    "MO": "Missouri",
    "MT": "Montana",
    "NE": "Nebraska",
    "NV": "Nevada",
    "NH": "New Hampshire",
    "NJ": "New Jersey",
    "NM": "New Mexico",
    "NY": "New York",
    "NC": "North Carolina",
    "ND": "North Dakota",
    "OH": "Ohio",
    "OK": "Oklahoma",
    "OR": "Oregon",
    "PA": "Pennsylvania",
    "RI": "Rhode Island",
    "SC": "South Carolina",
    "SD": "South Dakota",
    "TN": "Tennessee",
    "TX": "Texas",
    "UT": "Utah",
    "VT": "Vermont",
    "VA": "Virginia",
    "WA": "Washington",
    "WV": "West Virginia",
    "WI": "Wisconsin",
    "WY": "Wyoming",
}


def iso_date(day_first: str) -> str:
    """NHTSA sends 25/08/2022, which reads as an American date but is not one."""
    parts = day_first.split("/")
    return "-".join(reversed(parts)) if len(parts) == 3 else day_first


class Providers:
    def __init__(self, client: httpx.AsyncClient) -> None:
        self._http = client
        self._cache = TtlCache(ttl_s=900)

    async def fetch(self, service: str, url: str, params: dict[str, Any], keep: bool = True) -> Any:
        """`keep=False` skips the cache, for large files whose useful part is cached elsewhere."""
        key = url + repr(sorted(params.items()))
        if (hit := self._cache.get(key)) is not None:
            return hit
        reason = "no response"
        for attempt in range(2):
            try:
                r = await self._http.get(url, params=params)
                if r.status_code == 200:
                    data = r.json()
                    if keep:
                        self._cache.put(key, data)
                    return data
                reason = f"HTTP {r.status_code}"
                if r.status_code < 500 and r.status_code != 429:
                    break
            except (httpx.HTTPError, ValueError) as exc:
                reason = type(exc).__name__
            if attempt == 0:
                await asyncio.sleep(0.4)
        raise UpstreamError(service, reason)

    async def _get(self, service: str, url: str, params: dict[str, Any]) -> Any:
        return await self.fetch(service, url, params)

    async def geocode(self, query: str, limit: int = 5) -> list[Place]:
        """US places. Accepts 'Truckee', 'Truckee, CA' or 'Truckee, California'."""
        name, _, region = (part.strip() for part in query.partition(","))
        region = STATE_NAMES.get(region.upper()[:2], region) if len(region) == 2 else region
        data = await self._get(
            "Place search",
            "https://geocoding-api.open-meteo.com/v1/search",
            {"name": name, "count": 20, "language": "en", "format": "json", "countryCode": "US"},
        )
        found = [r for r in data.get("results", []) if r.get("country_code") == "US"]
        if region:
            found = [r for r in found if r.get("admin1", "").lower().startswith(region.lower())]
        places: list[Place] = []
        for r in found:
            label = ", ".join(x for x in (r["name"], r.get("admin1")) if x)
            if all(p.label != label for p in places):
                places.append(Place(r["latitude"], r["longitude"], label))
        return places[:limit]

    async def routes(self, a: Place, b: Place) -> list[Route]:
        """Fastest first, then any alternatives the router knows."""
        try:
            data = await self._get(
                "Routing",
                "https://router.project-osrm.org/route/v1/driving/"
                f"{a.lon:.5f},{a.lat:.5f};{b.lon:.5f},{b.lat:.5f}",
                {
                    "overview": "full",
                    "geometries": "geojson",
                    "annotations": "speed,distance",
                    "alternatives": "2",
                },
            )
        except UpstreamError as exc:
            if "HTTP 400" in str(exc):
                raise NotFoundError("No driving route between those places.") from exc
            raise
        if not data.get("routes"):
            raise NotFoundError("No driving route between those places.")
        out = []
        for found in data["routes"]:
            note = found["legs"][0]["annotation"]
            points = [(lat, lon) for lon, lat in found["geometry"]["coordinates"]]
            n = min(len(points) - 1, len(note["speed"]))
            if n < 1:
                raise NotFoundError("Those places are at the same spot.")
            out.append(Route(points[: n + 1], note["speed"][:n], note["distance"][:n]))
        return out

    async def elevations(self, points: list[tuple[float, float]]) -> list[float]:
        chunks = [points[i : i + 100] for i in range(0, len(points), 100)]
        parts = await asyncio.gather(
            *(
                self._get(
                    "Elevation",
                    "https://api.open-meteo.com/v1/elevation",
                    {
                        "latitude": ",".join(f"{p[0]:.4f}" for p in c),
                        "longitude": ",".join(f"{p[1]:.4f}" for p in c),
                    },
                )
                for c in chunks
            )
        )
        return [float(e or 0.0) for part in parts for e in part["elevation"]]

    async def weather(
        self, points: list[tuple[float, float]], hours_ahead: list[float]
    ) -> list[Weather]:
        """The forecast for each point at the time the truck should get there."""
        data = await self._get(
            "Weather",
            "https://api.open-meteo.com/v1/forecast",
            {
                "latitude": ",".join(f"{p[0]:.3f}" for p in points),
                "longitude": ",".join(f"{p[1]:.3f}" for p in points),
                "hourly": "temperature_2m,wind_speed_10m,wind_direction_10m",
                "forecast_days": 5,
                "timezone": "UTC",
                "wind_speed_unit": "ms",
            },
        )
        rows = data if isinstance(data, list) else [data]
        out = []
        for row, ahead in zip(rows, hours_ahead, strict=True):
            hourly = row["hourly"]
            start = datetime.fromisoformat(hourly["time"][0]).replace(tzinfo=UTC)
            hour = round((datetime.now(UTC) - start).total_seconds() / 3600 + ahead)
            i = min(max(hour, 0), len(hourly["time"]) - 1)
            out.append(
                Weather(
                    hourly["temperature_2m"][i],
                    hourly["wind_speed_10m"][i],
                    hourly["wind_direction_10m"][i],
                )
            )
        return out

    async def complaints(self, model: str, year: int) -> list[dict[str, Any]]:
        try:
            data = await self._get(
                "NHTSA complaints",
                "https://api.nhtsa.gov/complaints/complaintsByVehicle",
                {"make": "RIVIAN", "model": model, "modelYear": year},
            )
        except UpstreamError as exc:
            if "HTTP 400" in str(exc):
                return []
            raise

        def iso(us: str) -> str:
            # Unlike recalls, complaint dates really are month first.
            parts = us.split("/")
            return f"{parts[2]}-{parts[0]:0>2}-{parts[1]:0>2}" if len(parts) == 3 else ""

        rows = [
            {
                "id": r.get("odiNumber", 0),
                "filed": iso(r.get("dateComplaintFiled", "")),
                "components": r.get("components", ""),
                "groups": groups_for(r.get("components", "")),
                "summary": r.get("summary", ""),
                "crash": bool(r.get("crash")),
                "fire": bool(r.get("fire")),
                "injuries": int(r.get("numberOfInjuries") or 0),
            }
            for r in data.get("results", [])
        ]
        return sorted(rows, key=lambda r: str(r["filed"]), reverse=True)

    async def recalls(self, model: str, year: int) -> list[dict[str, Any]]:
        try:
            data = await self._get(
                "NHTSA recalls",
                "https://api.nhtsa.gov/recalls/recallsByVehicle",
                {"make": "RIVIAN", "model": model, "modelYear": year},
            )
        except UpstreamError as exc:
            # NHTSA answers 400 when it has no records for a model and year.
            if "HTTP 400" in str(exc):
                return []
            raise
        return [
            {
                "campaign": r.get("NHTSACampaignNumber", ""),
                "date": iso_date(r.get("ReportReceivedDate", "")),
                "component": r.get("Component", ""),
                "summary": r.get("Summary", ""),
                "consequence": r.get("Consequence", ""),
                "remedy": r.get("Remedy", ""),
                "over_the_air": bool(r.get("overTheAirUpdate")),
                "do_not_drive": bool(r.get("parkIt")),
            }
            for r in data.get("results", [])
        ]
