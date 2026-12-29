"""A simulated vehicle that sends telemetry over real MQTT.

    python -m workers.vehicle --vehicles 3 --scenario cooling_failure

Drives come from the same simulator and detectors as the app. Messages wait in the outbox until
the ingest worker says it has stored them, so stopping the broker, the worker or the network
loses nothing while the vehicle keeps running.
"""

import argparse
import json
import logging
import random
import time
import uuid
from collections.abc import Callable
from typing import Any

from paho.mqtt.client import Client, MQTTMessage
from paho.mqtt.enums import MQTTErrorCode

from vehicle_intel.delivery import Backoff, Outbox, Priority
from vehicle_intel.drive import Tracker
from vehicle_intel.physics import MPS_PER_MPH
from vehicle_intel.simulator import SCENARIOS, Reading, simulate

from .common import (
    Broker,
    ack_topic,
    encode,
    log_json,
    status_topic,
    telemetry_topic,
)


class VehicleLink:
    """One vehicle's MQTT session, outbox and copy of its shadow.

    MQTT's own acknowledgement (QoS 1) only means the broker has a message. The outbox waits for
    a second one, sent by the ingest worker after the message is in the database.
    """

    def __init__(
        self,
        vehicle: str,
        broker: Broker,
        capacity: int = 5_000,
        clock: Callable[[], float] = time.time,
        threaded: bool = True,
    ) -> None:
        """With `threaded` off, the caller has to run the MQTT client's network loop."""
        self._threaded = threaded
        self.vehicle, self._broker, self._clock = vehicle, broker, clock
        self.boot = uuid.uuid4().hex[:12]  # sequence numbers restart with the vehicle
        self.outbox = Outbox(vehicle, capacity, ack_timeout=4.0)
        self.connected = False
        self.reconnects = 0
        self.settings: dict[str, Any] = {}
        self._backoff = Backoff(random.Random(vehicle + self.boot))
        self._retry_at = 0.0
        self.client = broker.client(vehicle)
        # The broker publishes this for us if the connection dies without a goodbye.
        self.client.will_set(status_topic(vehicle), '{"online":false}', qos=1, retain=True)
        self.client.on_connect = self._on_connect
        self.client.on_disconnect = self._on_disconnect
        self.client.on_message = self._on_message

    def connect_if_due(self) -> bool:
        """Tries to connect, waiting longer after each failure. True if an attempt was made."""
        now = self._clock()
        if self.connected or now < self._retry_at:
            return False
        self._retry_at = now + max(2.0, self._backoff.next())
        try:
            if self._threaded:
                self.client.loop_stop()  # left over from the last connection
            self.client.connect(self._broker.host, self._broker.port, self._broker.keepalive)
            if self._threaded:
                self.client.loop_start()
            return True
        except OSError as exc:
            log_json("connect_failed", vehicle=self.vehicle, error=type(exc).__name__)
            return False

    def _on_connect(self, client: Client, _u: Any, _f: Any, reason: Any, _p: Any) -> None:
        if reason.is_failure:
            log_json("refused", vehicle=self.vehicle, reason=str(reason))
            return
        client.subscribe(
            [
                (ack_topic(self.vehicle), 1),
                (self._broker.shadow_topic(self.vehicle, "update/delta"), 1),
            ]
        )
        client.publish(status_topic(self.vehicle), '{"online":true}', qos=1, retain=True)
        self.connected = True
        self.reconnects += 1
        self._backoff.reset()
        self.outbox.reconnected()
        log_json("connected", vehicle=self.vehicle, waiting=len(self.outbox))

    def _on_disconnect(self, _c: Client, _u: Any, _f: Any, reason: Any, _p: Any) -> None:
        if self.connected:
            log_json("disconnected", vehicle=self.vehicle, reason=str(reason))
        self.connected = False
        self._retry_at = self._clock() + self._backoff.next()

    def _on_message(self, _c: Client, _u: Any, m: MQTTMessage) -> None:
        try:
            data = json.loads(m.payload)
            if m.topic == ack_topic(self.vehicle):
                if data["boot"] == self.boot:
                    self.outbox.ack(int(s) for s in data["seqs"])
                return
            wanted = data["state"]
            if not isinstance(wanted, dict):
                raise TypeError("state")
        except (KeyError, TypeError, ValueError):
            log_json("bad_message", vehicle=self.vehicle, topic=m.topic)
            return
        # Do what the cloud asked, then report it so the difference disappears.
        self.settings.update(wanted)
        self.client.publish(
            self._broker.shadow_topic(self.vehicle, "update"),
            json.dumps({"state": {"reported": wanted}}),
            qos=1,
        )

    def send_due(self, limit: int = 100) -> int:
        if not self.connected:
            return 0
        due = self.outbox.due(self._clock(), limit)
        for m in due:
            info = self.client.publish(
                telemetry_topic(self.vehicle), encode(m, self.boot, self.outbox.oldest), qos=1
            )
            if info.rc != MQTTErrorCode.MQTT_ERR_SUCCESS:
                break
        return len(due)

    def close(self) -> None:
        self.client.disconnect()
        if self._threaded:
            self.client.loop_stop()

    def report(self, reported: dict[str, Any]) -> None:
        """The shadow holds only the latest state, so there is nothing to store and resend."""
        if self.connected:
            payload = json.dumps({"state": {"reported": reported}})
            self.client.publish(self._broker.shadow_topic(self.vehicle, "update"), payload, qos=1)


def telemetry_body(r: Reading) -> dict[str, Any]:
    return {
        "t": r.t,
        "speed_mph": round(r.speed_mps / MPS_PER_MPH, 1),
        "charge_pct": round(r.soc * 100, 1),
        "motor_c": round(r.motor_temp_c, 1),
        "pack_c": round(r.pack_temp_c, 1),
        "tires_psi": [round(p, 1) for p in r.tires_psi],
    }


def run(vehicles: int, scenario: str, seconds: int, speedup: float) -> None:
    broker = Broker.from_env()
    links = [VehicleLink(f"truck-{101 + i}", broker) for i in range(vehicles)]
    drives = [(simulate(SCENARIOS[scenario], i + 1, seconds), Tracker()) for i in range(vehicles)]
    for link in links:
        link.connect_if_due()
    due = time.monotonic()
    try:
        for second in range(seconds):
            for link, (readings, tracker) in zip(links, drives, strict=True):
                r = next(readings)
                now = time.time()
                link.outbox.add(now, Priority.ROUTINE, "telemetry", telemetry_body(r))
                for e in tracker.update(r):
                    if e.severity != "info":
                        body = {"code": e.code, "title": e.title, "severity": e.severity}
                        link.outbox.add(now, Priority.CRITICAL, "alert", body)
                if second % 5 == 0:
                    link.report(
                        {"charge_pct": round(r.soc * 100), "range_mi": round(tracker.range_mi)}
                    )
                link.connect_if_due()
                link.send_due()
            due += 1 / speedup
            time.sleep(max(0.0, due - time.monotonic()))
        deadline = time.monotonic() + 30
        while any(len(x.outbox) for x in links) and time.monotonic() < deadline:
            for link in links:
                link.connect_if_due()
                link.send_due()
            time.sleep(0.2)
    finally:
        for link in links:
            log_json("finished", vehicle=link.vehicle, waiting=len(link.outbox),
                     resent=link.outbox.resent, dropped=link.outbox.dropped)  # fmt: skip
            link.close()


if __name__ == "__main__":
    logging.basicConfig(level=logging.INFO, format="%(message)s")
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawTextHelpFormatter)
    p.add_argument("--vehicles", type=int, default=3)
    p.add_argument("--scenario", choices=SCENARIOS, default="cooling_failure")
    p.add_argument("--seconds", type=int, default=3600)
    p.add_argument("--speedup", type=float, default=1.0)
    a = p.parse_args()
    run(a.vehicles, a.scenario, a.seconds, a.speedup)
