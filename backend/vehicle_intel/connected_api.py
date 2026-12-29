"""HTTP routes for satellites, connectivity and missions. Included by app.py."""

import asyncio
import json
import time
from functools import lru_cache
from typing import Annotated, Any, Literal

from fastapi import APIRouter, HTTPException, Path, Query, Request, Response
from pydantic import BaseModel, Field

from .mission import (
    FAULT_LABELS,
    FLEET_EVENTS,
    MISSIONS,
    Mission,
    VehicleFault,
    cached_mission,
    custom,
    fleet_network,
    play,
)
from .network import FAULT_NAMES, LINKS, SIGNAL_FEATURES, NetworkFault, Policy
from .outage import outage_report
from .satellites import (
    DEFAULT_MIN_ELEVATION,
    REFRESH_S,
    elements_payload,
    outlook,
    saved_constellation,
)
from .simulator import Fault
from .trip import DATA

router = APIRouter()
REPLAY = {"Cache-Control": "public, max-age=3600, s-maxage=86400"}
NETWORK_REPORT = DATA.with_name("network_report.json")
LOAD_REPORT = DATA.with_name("load_report.json")

Lat = Annotated[float, Query(ge=-90, le=90)]
Lon = Annotated[float, Query(ge=-180, le=180)]
MinElevation = Annotated[float, Query(ge=5, le=80)]


def _json(data: Any, headers: dict[str, str]) -> Response:
    body = data if isinstance(data, str) else json.dumps(data, separators=(",", ":"))
    return Response(body, media_type="application/json", headers=headers)


@router.get("/api/satellites/elements")
async def satellite_elements(request: Request, saved: bool = False) -> Response:
    """Orbital elements for the whole constellation, for drawing it in the browser.

    The only route that goes to CelesTrak. The CDN keeps the answer for as long as CelesTrak
    keeps its own, so all visitors together cause about one download per published update.
    With `saved`, the elements kept in the repository, which missions use so they never change.
    """
    if saved:
        return _json(elements_payload(saved_constellation(), time.time()), REPLAY)
    group = await request.app.state.constellation.get(direct=True)
    keep = 600 if group.source == "snapshot" else REFRESH_S
    return _json(
        elements_payload(group, time.time()),
        {"Cache-Control": f"public, max-age=600, s-maxage={keep}, stale-while-revalidate=86400"},
    )


@router.get("/api/satellites/outlook")
async def satellite_outlook(
    request: Request,
    response: Response,
    lat: Lat,
    lon: Lon,
    hours: Annotated[float, Query(gt=0, le=12)] = 3,
    min_elevation: MinElevation = DEFAULT_MIN_ELEVATION,
) -> dict[str, Any]:
    """Satellites in view now, passes and gaps for one place. Calculated from orbits only."""
    group = await request.app.state.constellation.get()
    # Whole minutes, so that visitors asking about the same place share a cached answer.
    start = time.time() // 60 * 60
    response.headers["Cache-Control"] = "public, s-maxage=60"
    return await asyncio.to_thread(outlook, group, lat, lon, start, hours, min_elevation)


@router.get("/api/missions")
def missions() -> dict[str, Any]:
    return {
        "missions": [
            {
                "id": m.id, "name": m.name, "summary": m.summary, "place": m.place,
                "seed": m.seed, "seconds": m.seconds,
            }
            for m in MISSIONS.values()
        ],
        "network_faults": [{"id": k, "name": v} for k, v in FAULT_NAMES.items()],
        "vehicle_faults": [{"id": k.value, "name": v} for k, v in FAULT_LABELS.items()],
        "links": [
            {
                "id": s.id, "name": s.name, "latency_ms": s.latency_ms, "loss_pct": s.loss * 100,
                "mbps": s.mbps, "watts": s.watts, "attach_s": s.attach_s,
            }
            for s in LINKS.values()
        ],
    }  # fmt: skip


Seed = Annotated[int, Path(ge=0, le=1_000_000)]


@router.get("/api/missions/{mission_id}/{seed}")
def mission(mission_id: str, seed: Seed) -> Response:
    if mission_id not in MISSIONS:
        raise HTTPException(404, "No such mission.")
    return _json(cached_mission(mission_id, seed), REPLAY)


class FaultIn(BaseModel):
    kind: Literal[
        "cellular_outage", "satellite_loss", "high_latency", "packet_loss",
        "broker_disconnect", "backend_down", "gps_loss",
    ]  # fmt: skip
    at: int = Field(ge=0, le=900)
    duration: int = Field(ge=5, le=600)


class VehicleFaultIn(BaseModel):
    fault: Literal[
        "motor_cooling", "motor_temp_sensor", "tire_leak", "pack_resistance", "pack_overheat"
    ]
    at: int = Field(ge=0, le=900)


Weight = Annotated[float, Field(ge=0, le=1)]


class PolicyIn(BaseModel):
    latency: Weight = 0.25
    reliability: Weight = 0.35
    bandwidth: Weight = 0.15
    energy: Weight = 0.10
    quality: Weight = 0.15
    margin: Weight = 0.06
    predictive: bool = True


class MissionIn(BaseModel):
    base: str = "demo"
    seed: int = Field(1, ge=0, le=1_000_000)
    network_faults: list[FaultIn] = Field(default_factory=list, max_length=8)
    vehicle_fault: VehicleFaultIn | None = None
    min_elevation: float = Field(DEFAULT_MIN_ELEVATION, ge=5, le=80)
    rain: float = Field(0.0, ge=0, le=1)
    policy: PolicyIn = Field(default_factory=PolicyIn)
    # True plays the mission as published, ignoring everything here except the seed and policy.
    preset: bool = False


def to_mission(body: MissionIn) -> tuple[Mission, Policy]:
    if body.base not in MISSIONS:
        raise HTTPException(404, "No such mission.")
    policy = Policy(**body.policy.model_dump())
    if body.preset:
        return MISSIONS[body.base], policy
    fault = body.vehicle_fault
    mission = custom(
        body.base,
        [NetworkFault(f.kind, f.at, f.duration) for f in body.network_faults],
        VehicleFault(Fault(fault.fault), fault.at) if fault else None,
        body.min_elevation,
        body.rain,
    )
    return mission, policy


@router.post("/api/missions/run")
async def run_custom(body: MissionIn) -> Response:
    """The Simulation Lab: a known road with the visitor's own faults and priorities."""
    m, policy = to_mission(body)
    return _json(await asyncio.to_thread(play, m, body.seed, policy), {"Cache-Control": "no-store"})


@router.get("/api/fleet/network")
def fleet(event: str = "none") -> Response:
    if event not in FLEET_EVENTS:
        raise HTTPException(404, "No such event.")
    return _json(fleet_network(event), REPLAY)


@lru_cache(maxsize=1)
def _reports() -> dict[str, Any]:
    return {
        "outage_model": {**outage_report(), "labels": dict(SIGNAL_FEATURES)},
        "policies": json.loads(NETWORK_REPORT.read_text()),
        "load": json.loads(LOAD_REPORT.read_text()) if LOAD_REPORT.exists() else None,
    }


@router.get("/api/connectivity/report")
def connectivity_report() -> Response:
    """Test results: outage prediction, connection policies and the MQTT load test."""
    return _json(_reports(), REPLAY)
