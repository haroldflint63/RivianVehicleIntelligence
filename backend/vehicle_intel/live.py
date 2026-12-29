"""Live fleet over a WebSocket.

The hard part of streaming from serverless functions is that connections get cut (here, after
at most five minutes) and the next one may reach a different machine. This design keeps no
session on the server. A truck's whole state is a pure function of its seed, the faults the
viewer injected, and the time, so the browser remembers those three things and any server can
carry on from exactly where the last one stopped.
"""

import asyncio
import json
import time
from collections.abc import Iterator
from dataclasses import asdict, dataclass
from typing import Annotated, Any, Literal

from fastapi import WebSocket, WebSocketDisconnect
from pydantic import BaseModel, Field, TypeAdapter, ValidationError

from .detectors import Event, c_to_f
from .drive import Drive, Tracker, run_drive
from .physics import MPS_PER_MPH
from .simulator import SCENARIOS, Fault, Injection, Reading, simulate

PROTOCOL = 1
LIVE_SECONDS = 3600  # length of a session in simulated time
FRAME_SECONDS = 5  # simulated time per frame
PACE_S = 0.5  # real time per frame, so sessions run at ten times real speed
START_AT = 240  # the detectors have finished learning by then
MAX_LIVE = 40  # connections per server instance
HANDOVER_S = 240  # ask the browser to reconnect before the platform cuts the connection
START_TIMEOUT_S = 10
MAX_MESSAGE = 4_000


@dataclass(frozen=True)
class Truck:
    name: str
    route: str
    scenario: str
    seed: int
    scheduled: Injection | None = None


# Two faults are scheduled so that something happens even if the viewer only watches.
TRUCKS: tuple[Truck, ...] = (
    Truck("Truck 101", "City and highway", "normal", 1),
    Truck("Truck 102", "Mountain pass", "mountain_climb", 2),
    Truck("Truck 103", "City and highway", "normal", 3),
    Truck("Truck 104", "City and highway", "normal", 4, Injection(Fault.TIRE, 215)),
    Truck("Truck 105", "Winter route", "winter_drive", 5),
    Truck("Truck 106", "City and highway", "normal", 6),
    Truck("Truck 107", "Mountain pass", "mountain_climb", 7),
    Truck("Truck 108", "City and highway", "normal", 8),
    Truck("Truck 109", "City and highway", "normal", 9, Injection(Fault.COOLING, 250)),
    Truck("Truck 110", "Winter route", "winter_drive", 10),
    Truck("Truck 111", "City and highway", "normal", 11),
    Truck("Truck 112", "City and highway", "normal", 12),
)

COLUMNS = (
    "speed_mph", "charge_pct", "range_mi", "motor_f", "motor_expected_f",
    "tire_fl", "tire_fr", "tire_rl", "tire_rr",
)  # fmt: skip


class InjectionIn(BaseModel):
    truck: int = Field(ge=0, lt=len(TRUCKS))
    fault: Literal[
        "motor_cooling", "motor_temp_sensor", "tire_leak", "pack_resistance", "pack_overheat"
    ]
    at: int = Field(ge=START_AT, lt=LIVE_SECONDS)


class Start(BaseModel):
    type: Literal["start"]
    v: Literal[1]
    # Where to carry on from after a reconnect. Frames up to this time are not resent.
    resume_from: int | None = Field(None, ge=START_AT, lt=LIVE_SECONDS)
    injections: list[InjectionIn] = Field(default_factory=list, max_length=len(TRUCKS))


class Inject(BaseModel):
    type: Literal["inject"]
    truck: int = Field(ge=0, lt=len(TRUCKS))
    fault: Literal[
        "motor_cooling", "motor_temp_sensor", "tire_leak", "pack_resistance", "pack_overheat"
    ]


class Ping(BaseModel):
    type: Literal["ping"]
    id: int


CLIENT_MESSAGE: TypeAdapter[Start | Inject | Ping] = TypeAdapter(
    Annotated[Start | Inject | Ping, Field(discriminator="type")]
)


def injection_for(truck: int, injections: list[InjectionIn]) -> Injection | None:
    """A truck carries one fault at a time, and a scheduled one comes first."""
    if TRUCKS[truck].scheduled:
        return TRUCKS[truck].scheduled
    found = next((i for i in injections if i.truck == truck), None)
    return Injection(Fault(found.fault), found.at) if found else None


def truck_drive(truck: int, injections: list[InjectionIn], t: int) -> Drive:
    """One truck's drive up to time t, for the copilot."""
    spec = TRUCKS[truck]
    drive = run_drive(
        spec.scenario, spec.seed, LIVE_SECONDS, injection=injection_for(truck, injections)
    )
    keep = t + 1
    return Drive(
        drive.scenario, drive.seed, drive.truth, drive.readings[:keep],
        drive.expected_motor_c[:keep], drive.range_mi[:keep],
        [e for e in drive.events if e.t <= t],
    )  # fmt: skip


class LiveTruck:
    def __init__(self, index: int, injection: Injection | None) -> None:
        self.index = index
        self.injection = injection
        spec = TRUCKS[index]
        self._readings: Iterator[Reading] = simulate(
            SCENARIOS[spec.scenario], spec.seed, LIVE_SECONDS, injection=injection
        )
        self._tracker = Tracker()
        self._last: Reading | None = None

    def advance(self, seconds: int) -> list[Event]:
        events: list[Event] = []
        for _ in range(seconds):
            self._last = next(self._readings)
            events += self._tracker.update(self._last)
        return events

    def row(self) -> list[float]:
        r = self._last
        assert r is not None
        return [
            round(r.speed_mps / MPS_PER_MPH),
            round(r.soc * 100, 1),
            round(self._tracker.range_mi),
            round(c_to_f(r.motor_temp_c), 1),
            round(c_to_f(self._tracker.expected_motor_c), 1),
            *(round(p, 1) for p in r.tires_psi),
        ]


class Fleet:
    """All trucks at one moment. Built from scratch on every connection."""

    def __init__(self, injections: list[InjectionIn]) -> None:
        self.injections = list(injections)
        self.trucks = [LiveTruck(i, injection_for(i, self.injections)) for i in range(len(TRUCKS))]
        self.t = 0

    def step(self) -> dict[str, Any]:
        events = [
            {"truck": truck.index, **asdict(e)}
            for truck in self.trucks
            for e in truck.advance(FRAME_SECONDS)
        ]
        self.t += FRAME_SECONDS
        return {
            "type": "frame",
            "t": self.t,
            "trucks": [truck.row() for truck in self.trucks],
            "events": events,
        }

    def run_to(self, t: int) -> list[dict[str, Any]]:
        frames = []
        while self.t < t:
            frames.append(self.step())
        return frames

    @property
    def finished(self) -> bool:
        return self.t + FRAME_SECONDS > LIVE_SECONDS

    def inject(self, truck: int, fault: Fault) -> InjectionIn | None:
        """Switches a fault on from now. None if this truck already has one."""
        if self.trucks[truck].injection:
            return None
        added = InjectionIn(truck=truck, fault=fault.value, at=self.t)  # type: ignore[arg-type]
        rebuilt = LiveTruck(truck, Injection(fault, self.t))
        rebuilt.advance(self.t)
        self.trucks[truck] = rebuilt
        self.injections.append(added)
        return added


async def _send(ws: WebSocket, message: dict[str, Any]) -> None:
    await ws.send_text(json.dumps(message, separators=(",", ":")))


async def _receive(ws: WebSocket) -> Start | Inject | Ping:
    text = await ws.receive_text()
    if len(text) > MAX_MESSAGE:
        raise ValueError("too long")
    return CLIENT_MESSAGE.validate_json(text)


async def serve_live(ws: WebSocket) -> None:
    await ws.accept()
    try:
        try:
            start = await asyncio.wait_for(_receive(ws), START_TIMEOUT_S)
        except TimeoutError:
            await ws.close(1008, "No start message")
            return
        if not isinstance(start, Start):
            await ws.close(1008, "Send a start message first")
            return
        await _run(ws, start)
    except (ValidationError, ValueError):
        await ws.close(1008, "Invalid message")
    except WebSocketDisconnect:
        pass


async def _run(ws: WebSocket, start: Start) -> None:
    opened = time.monotonic()
    fleet = Fleet(start.injections)
    # Catching up on a long session takes about a second, so keep it off the event loop.
    past = await asyncio.to_thread(fleet.run_to, start.resume_from or START_AT)
    resumed = start.resume_from is not None
    await _send(ws, {
        "type": "hello",
        "v": PROTOCOL,
        "t": fleet.t,
        "resumed": resumed,
        "speedup": FRAME_SECONDS / PACE_S if PACE_S else None,
        "columns": COLUMNS,
        "trucks": [
            {"name": t.name, "route": t.route,
             "fault": t.scheduled.fault.value if t.scheduled else None,
             "fault_at": t.scheduled.at if t.scheduled else None}
            for t in TRUCKS
        ],
        "history": [] if resumed else past,
    })  # fmt: skip

    async def listen() -> None:
        while True:
            message = await _receive(ws)
            if isinstance(message, Ping):
                await _send(ws, {"type": "pong", "id": message.id})
            elif isinstance(message, Inject):
                added = fleet.inject(message.truck, Fault(message.fault))
                await _send(
                    ws,
                    {"type": "injected", **added.model_dump()}
                    if added
                    else {"type": "rejected", "truck": message.truck,
                          "reason": "This truck already has a fault."},
                )  # fmt: skip
            else:
                raise ValueError("already started")

    listener = asyncio.create_task(listen())
    try:
        due = time.monotonic()
        while not fleet.finished:
            due += PACE_S
            # Wakes early if the listener fails, which includes the browser going away.
            done, _ = await asyncio.wait({listener}, timeout=max(0.0, due - time.monotonic()))
            if done:
                listener.result()
            if time.monotonic() - opened > HANDOVER_S:
                await _send(ws, {"type": "handover"})
                await ws.close(1012)
                return
            await _send(ws, fleet.step())
        await _send(ws, {"type": "end"})
        await ws.close(1000)
    finally:
        listener.cancel()
        await asyncio.gather(listener, return_exceptions=True)
