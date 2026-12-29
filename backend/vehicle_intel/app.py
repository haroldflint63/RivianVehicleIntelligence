"""HTTP API. Stateless: any instance can answer any request."""

import asyncio
import json
import logging
import os
import time
from collections import defaultdict, deque
from collections.abc import AsyncIterator, Awaitable, Callable
from contextlib import asynccontextmanager
from dataclasses import asdict
from functools import lru_cache
from typing import Annotated, Any, Literal
from urllib.parse import urlsplit

import httpx
from fastapi import Depends, FastAPI, HTTPException, Path, Query, Request, Response, WebSocket
from fastapi.responses import JSONResponse
from pydantic import BaseModel, Field, StringConstraints

from . import tracing
from .connected_api import MissionIn, router, to_mission
from .connected_tools import Connection
from .copilot import Copilot
from .detectors import c_to_f
from .drive import Drive, run_drive
from .features import FEATURES
from .insights import explain, insights, model_report
from .live import LIVE_SECONDS, MAX_LIVE, TRUCKS, InjectionIn, serve_live, truck_drive
from .mission import WARMUP_S
from .physics import MPS_PER_MPH
from .providers import NotFoundError, Place, Providers, UpstreamError
from .reliability import search, summarise
from .satellites import ConstellationSource
from .simulator import SCENARIOS
from .telemetry import (
    ChartError,
    ChartSpec,
    TelemetryFileError,
    build_chart,
    from_csv,
    to_csv,
)
from .trip import DATA, load_stations, plan_trip

logging.basicConfig(level=logging.INFO, format="%(message)s")
log = logging.getLogger("vehicle_intel")
VERSION = "6.0.0"
BENCHMARK = DATA.with_name("benchmark.json")


class RateLimiter:
    """Sliding window per client and route. Per instance, so it slows abuse rather than
    enforcing a hard global quota."""

    def __init__(self, window_s: float = 60.0) -> None:
        self._window = window_s
        self._hits: defaultdict[str, deque[float]] = defaultdict(deque)

    def allow(self, key: str, limit: int) -> bool:
        now = time.monotonic()
        if len(self._hits) > 5_000:
            self._hits.clear()
        hits = self._hits[key]
        while hits and now - hits[0] > self._window:
            hits.popleft()
        if len(hits) >= limit:
            return False
        hits.append(now)
        return True


LIMITS = {
    "/api/live": 20,
    "/api/copilot": 8,
    "/api/trip": 15,
    "/api/places": 60,
    "/api/recalls": 30,
    "/api/complaints": 30,
    "/api/telemetry": 10,
    "/api/chart": 60,
    "/api/missions/run": 20,
    "/api/satellites/outlook": 60,
}


@asynccontextmanager
async def lifespan(app: FastAPI) -> AsyncIterator[None]:
    client = httpx.AsyncClient(timeout=12, headers={"User-Agent": "vehicle-intelligence-demo/6.0"})
    app.state.providers = Providers(client)
    # Set by Vercel. Many instances share one CDN copy of the orbits instead of each fetching.
    app.state.constellation = ConstellationSource(
        client, mirror=os.environ.get("VERCEL_PROJECT_PRODUCTION_URL")
    )
    app.state.copilot = Copilot(
        client,
        app.state.providers,
        os.environ.get("GROQ_API_KEY", ""),
        app.state.constellation,
    )
    yield
    await client.aclose()


app = FastAPI(
    title="Vehicle Intelligence API",
    version=VERSION,
    lifespan=lifespan,
    docs_url="/api/docs",
    openapi_url="/api/openapi.json",
    redoc_url=None,
    description="Simulated EV telemetry with physics-based fault detection, live trip planning, "
    "recalls and a grounded copilot. Independent project, not affiliated with Rivian.",
)
app.include_router(router)
tracing.enable(app)
app.state.limiter = RateLimiter()
app.state.live_count = 0


@app.middleware("http")
async def guard_and_log(
    request: Request, call_next: Callable[[Request], Awaitable[Response]]
) -> Response:
    start = time.perf_counter()
    path = request.url.path
    # Vercel overwrites x-real-ip, so a client cannot choose its own value there.
    who = request.headers.get("x-real-ip") or (request.client.host if request.client else "?")
    limit = LIMITS.get(path)
    if limit and not request.app.state.limiter.allow(f"{who}:{path}", limit):
        response: Response = JSONResponse(
            {"detail": "Too many requests. Try again in a minute."}, 429, {"Retry-After": "60"}
        )
    else:
        response = await call_next(request)
    response.headers["X-Content-Type-Options"] = "nosniff"
    log.info(
        json.dumps(
            {
                "path": path,
                "status": response.status_code,
                "ms": round((time.perf_counter() - start) * 1000),
            }
        )
    )
    return response


@app.exception_handler(UpstreamError)
async def upstream_failed(_: Request, exc: Exception) -> JSONResponse:
    log.warning("upstream %s", exc)
    service = exc.service if isinstance(exc, UpstreamError) else "A data source"
    return JSONResponse({"detail": f"{service} is not responding. Try again shortly."}, 502)


@app.exception_handler(NotFoundError)
async def nothing_found(_: Request, exc: Exception) -> JSONResponse:
    return JSONResponse({"detail": str(exc)}, 404)


class Message(BaseModel):
    role: Literal["user", "assistant"]
    content: Annotated[str, StringConstraints(min_length=1, max_length=1200)]


class CopilotIn(BaseModel):
    messages: list[Message] = Field(min_length=1, max_length=12)
    scenario: str = "normal"
    seed: int = Field(1, ge=0, le=1_000_000)
    t: int = Field(0, ge=0, le=LIVE_SECONDS - 1)
    # Set when asking about a truck in the live fleet instead of a recorded drive.
    truck: int | None = Field(None, ge=0, lt=len(TRUCKS))
    injections: list[InjectionIn] = Field(default_factory=list, max_length=len(TRUCKS))
    engineer: bool = False
    # Set when a connected mission is on screen.
    mission: MissionIn | None = None


@app.get("/api/health")
async def health(request: Request) -> dict[str, Any]:
    updated, stations = load_stations()
    return {
        "status": "ok",
        "version": VERSION,
        "chargers": len(stations),
        "charger_data_updated": updated,
        "copilot_model": bool(os.environ.get("GROQ_API_KEY")),
    }


@app.get("/api/scenarios")
async def scenarios() -> list[dict[str, Any]]:
    return [
        {
            "id": s.id,
            "name": s.name,
            "summary": s.summary,
            "fault": s.fault.value,
            "demo_seed": s.demo_seed,
        }
        for s in SCENARIOS.values()
    ]


@lru_cache(maxsize=32)
def cached_drive(scenario: str, seed: int) -> Drive:
    return run_drive(scenario, seed)


def known_drive(scenario: str, seed: Annotated[int, Path(ge=0, le=1_000_000)]) -> Drive:
    if scenario not in SCENARIOS:
        raise HTTPException(404, "No such scenario.")
    return cached_drive(scenario, seed)


KnownDrive = Annotated[Drive, Depends(known_drive)]
FOREVER = {"Cache-Control": "public, max-age=3600, s-maxage=86400"}


def drive_payload(d: Drive) -> str:
    rs = d.readings
    return json.dumps(
        {
            "scenario": d.scenario.id,
            "name": d.scenario.name,
            "summary": d.scenario.summary,
            "seed": d.seed,
            "truth": {"fault": d.truth.fault.value, "onset_s": d.truth.onset_s},
            "insights": insights(d),
            "series": {
                "speed_mph": [round(r.speed_mps / MPS_PER_MPH, 1) for r in rs],
                "power_kw": [round(r.power_w / 1000, 1) for r in rs],
                "soc": [round(r.soc, 4) for r in rs],
                "range_mi": [round(x) for x in d.range_mi],
                "motor_f": [round(c_to_f(r.motor_temp_c), 1) for r in rs],
                "motor_expected_f": [round(c_to_f(x), 1) for x in d.expected_motor_c],
                "pack_f": [round(c_to_f(r.pack_temp_c), 1) for r in rs],
                "outside_f": [round(c_to_f(r.outside_c), 1) for r in rs],
                "voltage": [round(r.voltage_v, 1) for r in rs],
                "grade_pct": [round(r.grade * 100, 1) for r in rs],
                "tires": [[round(r.tires_psi[i], 1) for r in rs] for i in range(4)],
            },
            "events": [asdict(e) for e in d.events],
        },
        separators=(",", ":"),
    )


@app.get("/api/drives/{scenario}/{seed}")
def drive(d: KnownDrive) -> Response:
    # A drive never changes for a given seed, so let the CDN keep it.
    return Response(drive_payload(d), media_type="application/json", headers=FOREVER)


@app.get("/api/drives/{scenario}/{seed}/telemetry.csv")
def drive_csv(d: KnownDrive) -> Response:
    name = f"{d.scenario.id}-{d.seed}.csv"
    return Response(
        to_csv(d),
        media_type="text/csv",
        headers={**FOREVER, "Content-Disposition": f'attachment; filename="{name}"'},
    )


@app.get("/api/drives/{scenario}/{seed}/explain")
def drive_explain(
    d: KnownDrive,
    system: Literal["cooling", "tire", "battery"],
    t: Annotated[int, Query(ge=0, lt=720)],
    horizon: Literal["30", "60", "120"] = "60",
) -> dict[str, Any]:
    return explain(d, t, system, int(horizon))


@app.get("/api/drives/{scenario}/{seed}/report.pdf")
def drive_report(d: KnownDrive, t: Annotated[int, Query(ge=0, lt=720)] = 719) -> Response:
    # Imported here because the PDF library is only needed for this route.
    from .report import build_report

    name = f"health-report-{d.scenario.id}-{d.seed}.pdf"
    return Response(
        build_report(d, t, cached_drive),
        media_type="application/pdf",
        headers={"Content-Disposition": f'attachment; filename="{name}"'},
    )


class ChartIn(BaseModel):
    spec: ChartSpec
    scenario: str = "normal"
    seed: int = Field(1, ge=0, le=1_000_000)
    t: int = Field(719, ge=0, lt=720)


@app.post("/api/chart")
def chart(body: ChartIn) -> dict[str, Any]:
    d = known_drive(body.scenario, body.seed)
    try:
        return build_chart(body.spec, d, body.t, cached_drive)
    except ChartError as exc:
        raise HTTPException(422, str(exc)) from exc


@app.post("/api/telemetry")
async def telemetry(request: Request) -> Response:
    """Runs the detectors and models over an uploaded CSV. The file is not stored."""
    raw = bytearray()
    async for chunk in request.stream():
        raw += chunk
        if len(raw) > 1_000_000:
            raise HTTPException(413, "The file is larger than 1 MB.")
    try:
        d = await asyncio.to_thread(from_csv, raw.decode("utf-8"))
    except UnicodeDecodeError as exc:
        raise HTTPException(422, "That does not look like a text CSV file.") from exc
    except TelemetryFileError as exc:
        raise HTTPException(422, str(exc)) from exc
    return Response(await asyncio.to_thread(drive_payload, d), media_type="application/json")


@app.get("/api/models")
def models() -> dict[str, Any]:
    """Test results for the early-warning models, written by ml/train.py."""
    return {**model_report(), "labels": {f.id: f.label for f in FEATURES}}


@app.websocket("/api/live")
async def live(ws: WebSocket) -> None:
    """Streams the live fleet. The message format is described in docs/live-protocol.md."""
    origin = ws.headers.get("origin")
    hosts = {ws.headers.get("host"), ws.headers.get("x-forwarded-host")}
    who = ws.headers.get("x-real-ip") or (ws.client.host if ws.client else "?")
    # Refusing before accept() answers the handshake with HTTP 403.
    if origin and urlsplit(origin).netloc not in hosts:
        await ws.close(1008)
        return
    limiter: RateLimiter = ws.app.state.limiter
    if ws.app.state.live_count >= MAX_LIVE or not limiter.allow(
        f"{who}:/api/live", LIMITS["/api/live"]
    ):
        await ws.close(1013)
        return
    ws.app.state.live_count += 1
    try:
        await serve_live(ws)
    finally:
        ws.app.state.live_count -= 1


@app.get("/api/benchmark")
def benchmark() -> Response:
    """Detector scores, written by scripts/benchmark.py."""
    return Response(
        BENCHMARK.read_text(),
        media_type="application/json",
        headers={"Cache-Control": "public, s-maxage=86400"},
    )


@app.get("/api/places")
async def places(
    request: Request, q: Annotated[str, Query(min_length=2, max_length=80)]
) -> list[dict[str, Any]]:
    return [asdict(p) for p in await request.app.state.providers.geocode(q)]


Lat = Annotated[float, Query(ge=-90, le=90)]
Lon = Annotated[float, Query(ge=-180, le=180)]
Label = Annotated[str, Query(min_length=1, max_length=120)]


@app.get("/api/trip")
async def trip(
    request: Request,
    response: Response,
    from_lat: Lat,
    from_lon: Lon,
    from_label: Label,
    to_lat: Lat,
    to_lon: Lon,
    to_label: Label,
    start_soc: Annotated[float, Query(ge=0.1, le=1.0)] = 0.8,
    reserve_soc: Annotated[float, Query(ge=0.05, le=0.3)] = 0.1,
    depart_in_hours: Annotated[int, Query(ge=0, le=48)] = 0,
) -> dict[str, Any]:
    plan = await plan_trip(
        request.app.state.providers,
        Place(from_lat, from_lon, from_label),
        Place(to_lat, to_lon, to_label),
        start_soc,
        reserve_soc,
        depart_in_hours,
        await request.app.state.constellation.get(),
    )
    # A GET so the CDN can hold it: the forecast barely changes in 15 minutes.
    response.headers["Cache-Control"] = "public, s-maxage=900, stale-while-revalidate=3600"
    return plan


@app.get("/api/recalls")
async def recalls(
    request: Request, model: Literal["R1T", "R1S"], year: Annotated[int, Query(ge=2021, le=2030)]
) -> list[dict[str, Any]]:
    found: list[dict[str, Any]] = await request.app.state.providers.recalls(model, year)
    return found


@app.get("/api/complaints")
async def complaints(
    request: Request,
    model: Literal["R1T", "R1S"],
    year: Annotated[int, Query(ge=2021, le=2030)],
    q: Annotated[str, Query(max_length=60)] = "",
) -> dict[str, Any]:
    """Owner reports sent to NHTSA. Unverified, and not a failure rate."""
    rows = search(await request.app.state.providers.complaints(model, year), q)
    return {**summarise(rows), "complaints": rows[:100]}


@app.post("/api/copilot")
async def copilot(request: Request, body: CopilotIn) -> dict[str, Any]:
    if body.scenario not in SCENARIOS:
        raise HTTPException(404, "No such scenario.")
    if body.messages[-1].role != "user":
        raise HTTPException(422, "The last message must be from the user.")
    connection = None
    if body.mission:
        mission, policy = to_mission(body.mission)
        connection = Connection(
            mission, body.mission.seed, min(body.t, mission.seconds - 1), policy
        )
        drive = await asyncio.to_thread(connection.drive)
        body.t = connection.t + WARMUP_S
    elif body.truck is None:
        drive = await asyncio.to_thread(cached_drive, body.scenario, body.seed)
    else:
        drive = await asyncio.to_thread(truck_drive, body.truck, body.injections, body.t)
    answer = await request.app.state.copilot.ask(
        [m.model_dump() for m in body.messages],
        drive,
        body.t,
        body.engineer,
        connection,
        (body.t, body.injections) if body.truck is not None else (700, []),
    )
    return asdict(answer)
