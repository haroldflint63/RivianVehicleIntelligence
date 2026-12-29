"""Connection settings and topics shared by the vehicle and the ingest worker.

The same code talks to a local Mosquitto broker and to AWS IoT Core. With no settings at all it
uses localhost. For AWS IoT, set MQTT_HOST to the account's data endpoint, MQTT_PORT to 8883 and
the three certificate paths; nothing here creates any cloud resource.
"""

import json
import logging
import os
import ssl
import time
from dataclasses import dataclass
from typing import Any

from paho.mqtt.client import Client
from paho.mqtt.enums import CallbackAPIVersion

from vehicle_intel.delivery import Message, Priority

log = logging.getLogger("workers")
PROTOCOL = 1


@dataclass(frozen=True)
class Broker:
    host: str = "localhost"
    port: int = 1883
    ca: str | None = None
    cert: str | None = None
    key: str | None = None
    keepalive: int = 20
    shadow_prefix: str = "$aws/things"

    @staticmethod
    def from_env() -> "Broker":
        e = os.environ
        return Broker(
            e.get("MQTT_HOST", "localhost"),
            int(e.get("MQTT_PORT", "1883")),
            e.get("MQTT_CA") or None,
            e.get("MQTT_CERT") or None,
            e.get("MQTT_KEY") or None,
            shadow_prefix=e.get("SHADOW_PREFIX") or "$aws/things",
        )

    def shadow_topic(self, vehicle: str, what: str) -> str:
        """The documented AWS IoT names, so the same client works there. Some brokers refuse
        topics that start with $, hence the setting."""
        return f"{self.shadow_prefix}/{vehicle}/shadow/{what}"

    def client(self, client_id: str) -> Client:
        c = Client(CallbackAPIVersion.VERSION2, client_id=client_id, reconnect_on_failure=False)
        if self.cert:  # AWS IoT identifies each device by its own certificate
            c.tls_set(self.ca, self.cert, self.key, tls_version=ssl.PROTOCOL_TLS_CLIENT)
        c.max_inflight_messages_set(200)
        return c


def telemetry_topic(vehicle: str) -> str:
    return f"vi/{vehicle}/telemetry"


def ack_topic(vehicle: str) -> str:
    return f"vi/{vehicle}/acks"


def status_topic(vehicle: str) -> str:
    return f"vi/{vehicle}/status"


def encode(m: Message, boot: str, oldest: int) -> bytes:
    return json.dumps(
        {
            "v": PROTOCOL, "vehicle": m.vehicle, "boot": boot, "seq": m.seq, "oldest": oldest,
            "created": m.created, "priority": int(m.priority), "kind": m.kind, "body": m.body,
        },
        separators=(",", ":"),
    ).encode()  # fmt: skip


@dataclass(frozen=True)
class Envelope:
    message: Message
    boot: str
    oldest: int


def decode(payload: bytes, vehicle: str) -> Envelope:
    """Raises ValueError for anything malformed, or that names another vehicle."""
    try:
        d = json.loads(payload)
        if d["v"] != PROTOCOL or d["vehicle"] != vehicle or not isinstance(d["body"], dict):
            raise ValueError("wrong version, vehicle or body")
        seq, oldest = int(d["seq"]), int(d["oldest"])
        if seq < 1 or oldest < 1:
            raise ValueError("bad sequence number")
        message = Message(
            vehicle, seq, float(d["created"]), Priority(int(d["priority"])),
            str(d["kind"])[:40], d["body"],
        )  # fmt: skip
        return Envelope(message, str(d["boot"])[:40], oldest)
    except (KeyError, TypeError, ValueError) as exc:
        raise ValueError(f"malformed telemetry: {exc}") from exc


def log_json(event: str, **fields: Any) -> None:
    log.info(json.dumps({"ts": round(time.time(), 3), "event": event, **fields}))
