"""Getting telemetry from a vehicle to the cloud over a link that keeps failing.

This is the protocol only: it knows nothing about MQTT, sockets or clocks. Time is passed in and
messages come out, so the simulator, the tests and the real MQTT client all run this same code.

The guarantee is at-least-once delivery with duplicates removed on arrival:

* every message has a sequence number and stays in the `Outbox` until it is acknowledged;
* anything unacknowledged is sent again, waiting longer each time;
* critical alerts overtake routine telemetry, and are the last thing dropped if storage fills;
* the `Inbox` ignores repeats, accepts messages in any order, and knows what is still missing.
"""

import random
from collections.abc import Iterable
from dataclasses import dataclass, field
from enum import IntEnum
from typing import Any


class Priority(IntEnum):
    ROUTINE = 0  # one-second telemetry
    STATE = 1  # shadow updates
    CRITICAL = 2  # alerts


@dataclass(frozen=True)
class Message:
    vehicle: str
    seq: int
    created: float
    priority: Priority
    kind: str
    body: dict[str, Any]


@dataclass
class _Held:
    message: Message
    attempts: int = 0
    retry_at: float = 0.0


class Backoff:
    """Waits that double up to a limit, with jitter so a whole fleet does not return at once."""

    def __init__(self, rng: random.Random, first: float = 1.0, limit: float = 30.0) -> None:
        self._rng, self._first, self._limit = rng, first, limit
        self.attempts = 0

    def next(self) -> float:
        wait = min(self._limit, self._first * 2.0 ** min(self.attempts, 30))
        self.attempts += 1
        return wait * self._rng.uniform(0.5, 1.0)

    def reset(self) -> None:
        self.attempts = 0


class Outbox:
    """Messages the vehicle has not yet been told were received."""

    def __init__(
        self,
        vehicle: str,
        capacity: int = 2_000,
        ack_timeout: float = 2.0,
        max_wait: float = 16.0,
        first_seq: int = 1,
    ) -> None:
        self.vehicle, self.capacity = vehicle, capacity
        self._timeout, self._max_wait = ack_timeout, max_wait
        self._held: dict[int, _Held] = {}
        self._next = first_seq
        self.dropped = 0
        self.resent = 0

    def __len__(self) -> int:
        return len(self._held)

    @property
    def oldest(self) -> int:
        """Lowest sequence number still held. Sent with every message, so the receiver can tell
        "still on its way" from "dropped, will never come"."""
        return min(self._held, default=self._next)

    def held(self, priority: Priority) -> int:
        return sum(h.message.priority == priority for h in self._held.values())

    def add(self, now: float, priority: Priority, kind: str, body: dict[str, Any]) -> Message:
        if len(self._held) >= self.capacity:
            # Give up the oldest of the least important. Recent data says more about now.
            victim = min(self._held.values(), key=lambda h: (h.message.priority, h.message.seq))
            del self._held[victim.message.seq]
            self.dropped += 1
        message = Message(self.vehicle, self._next, now, priority, kind, body)
        self._held[self._next] = _Held(message)
        self._next += 1
        return message

    def due(self, now: float, limit: int) -> list[Message]:
        """What to send now: most important first, then oldest first."""
        ready = [h for h in self._held.values() if h.retry_at <= now]
        ready.sort(key=lambda h: (-h.message.priority, h.message.seq))
        for h in ready[:limit]:
            self.resent += h.attempts > 0
            h.retry_at = now + min(self._max_wait, self._timeout * 2.0 ** min(h.attempts, 20))
            h.attempts += 1
        return [h.message for h in ready[:limit]]

    def ack(self, seqs: Iterable[int]) -> None:
        for seq in seqs:
            self._held.pop(seq, None)

    def reconnected(self) -> None:
        """Whatever was in flight when the link died is unknown, so everything is due again."""
        for h in self._held.values():
            h.retry_at = 0.0


class Inbox:
    """The receiving side for one vehicle."""

    def __init__(self) -> None:
        self.through = 0  # everything up to here is settled
        self._ahead: set[int] = set()
        self._highest = 0
        self.accepted = 0
        self.duplicates = 0
        self.out_of_order = 0
        self.lost = 0

    def accept(self, seq: int, oldest: int = 0) -> bool:
        """True if this message is new. `oldest` is the lowest number the sender still holds."""
        new = seq > self.through and seq not in self._ahead
        if new:
            self.accepted += 1
            self.out_of_order += seq < self._highest
            self._highest = max(self._highest, seq)
            self._ahead.add(seq)
        else:
            self.duplicates += 1
        while self.through + 1 in self._ahead or self.through + 1 < oldest:
            self.through += 1
            if self.through in self._ahead:
                self._ahead.remove(self.through)
            else:
                self.lost += 1
        return new

    @property
    def missing(self) -> int:
        """Messages known to exist that have not arrived yet."""
        return max(0, self._highest - self.through - len(self._ahead))


def _merge(old: dict[str, Any], new: dict[str, Any]) -> dict[str, Any]:
    out = dict(old)
    for key, value in new.items():
        if value is None:
            out.pop(key, None)
        elif isinstance(value, dict):
            out[key] = _merge(out[key] if isinstance(out.get(key), dict) else {}, value)
        else:
            out[key] = value
    return out


def _difference(want: dict[str, Any], have: dict[str, Any]) -> dict[str, Any]:
    out: dict[str, Any] = {}
    for key, value in want.items():
        if isinstance(value, dict) and isinstance(have.get(key), dict):
            if nested := _difference(value, have[key]):
                out[key] = nested
        elif have.get(key) != value:
            out[key] = value
    return out


class VersionConflictError(Exception):
    """The update was based on an older version of the shadow."""


@dataclass
class Shadow:
    """A copy of the vehicle's state that can be read and changed while it is offline.

    Follows the documented behaviour of an AWS IoT Device Shadow: `desired` is what the cloud
    wants, `reported` is what the vehicle last said, null deletes a key, and `delta` is what the
    vehicle still has to do. Written from the public documentation; it is not Amazon's code.
    """

    desired: dict[str, Any] = field(default_factory=dict)
    reported: dict[str, Any] = field(default_factory=dict)
    version: int = 0
    timestamp: float = 0.0

    def update(self, request: dict[str, Any], now: float) -> dict[str, Any]:
        """Applies `{"state": {"desired": …, "reported": …}, "version": …}`."""
        state = request.get("state")
        if not isinstance(state, dict) or not all(
            part is None or isinstance(part, dict)
            for part in (state.get("desired", {}), state.get("reported", {}))
        ):
            raise ValueError("Missing or invalid state")
        if "version" in request and request["version"] != self.version:
            raise VersionConflictError
        for part in ("desired", "reported"):
            if part in state:
                new = {} if state[part] is None else _merge(getattr(self, part), state[part])
                setattr(self, part, new)
        self.version += 1
        self.timestamp = now
        return {"state": state, "version": self.version, "timestamp": round(now)}

    @property
    def delta(self) -> dict[str, Any]:
        return _difference(self.desired, self.reported)

    def document(self) -> dict[str, Any]:
        state: dict[str, Any] = {"desired": self.desired, "reported": self.reported}
        if self.delta:
            state["delta"] = self.delta
        return {"state": state, "version": self.version, "timestamp": round(self.timestamp)}
