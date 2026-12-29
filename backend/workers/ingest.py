"""Receives telemetry over MQTT, stores each message once, and tells the vehicle it is safe.

    python -m workers.ingest            # stores to telemetry.db, health on port 8081

The order matters: write to the database, commit, and only then acknowledge. If this process dies
at any point the vehicle sends the message again, and the primary key makes the repeat harmless.

It also plays the part of the AWS IoT Device Shadow service for brokers that do not have one.
Set SHADOW_SERVICE=aws when connected to AWS IoT Core, which does that job itself.
"""

import json
import logging
import os
import queue
import sqlite3
import threading
import time
from collections import defaultdict, deque
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any

from paho.mqtt.client import Client, MQTTMessage

from vehicle_intel.delivery import Inbox, Shadow, VersionConflictError

from .common import Broker, Envelope, ack_topic, decode, log_json

BATCH = 500
BATCH_WAIT_S = 0.02
SCHEMA = """
CREATE TABLE IF NOT EXISTS messages (
    vehicle TEXT NOT NULL, boot TEXT NOT NULL, seq INTEGER NOT NULL,
    created REAL NOT NULL, received REAL NOT NULL,
    priority INTEGER NOT NULL, kind TEXT NOT NULL, body TEXT NOT NULL,
    PRIMARY KEY (vehicle, boot, seq)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS alerts ON messages (vehicle, created) WHERE priority = 2;
CREATE TABLE IF NOT EXISTS shadows (vehicle TEXT PRIMARY KEY, document TEXT NOT NULL);
"""


class Store:
    """SQLite in WAL mode. Used from the worker thread only."""

    def __init__(self, path: str) -> None:
        self._db = sqlite3.connect(path, check_same_thread=False)
        self._db.execute("PRAGMA journal_mode=WAL")
        self._db.execute("PRAGMA synchronous=NORMAL")
        self._db.executescript(SCHEMA)

    def save(self, batch: list[tuple[Envelope, float]]) -> None:
        with self._db:
            self._db.executemany(
                "INSERT OR IGNORE INTO messages VALUES (?,?,?,?,?,?,?,?)",
                [
                    (e.message.vehicle, e.boot, e.message.seq, e.message.created, at,
                     int(e.message.priority), e.message.kind,
                     json.dumps(e.message.body, separators=(",", ":")))
                    for e, at in batch
                ],
            )  # fmt: skip

    def seen(self, vehicle: str, boot: str) -> list[int]:
        rows = self._db.execute(
            "SELECT seq FROM messages WHERE vehicle=? AND boot=? ORDER BY seq", (vehicle, boot)
        )
        return [r[0] for r in rows]

    def count(self) -> int:
        return int(self._db.execute("SELECT COUNT(*) FROM messages").fetchone()[0])

    def shadow(self, vehicle: str) -> Shadow:
        row = self._db.execute(
            "SELECT document FROM shadows WHERE vehicle=?", (vehicle,)
        ).fetchone()  # fmt: skip
        if row is None:
            return Shadow()
        d = json.loads(row[0])
        return Shadow(
            d["state"].get("desired", {}), d["state"].get("reported", {}), d["version"],
            d["timestamp"],
        )  # fmt: skip

    def save_shadow(self, vehicle: str, shadow: Shadow) -> None:
        with self._db:
            self._db.execute(
                "INSERT OR REPLACE INTO shadows VALUES (?,?)",
                (vehicle, json.dumps(shadow.document())),
            )

    def close(self) -> None:
        self._db.close()


class Ingest:
    def __init__(self, broker: Broker, path: str, shadow_service: bool = True) -> None:
        self._broker, self._serve_shadows = broker, shadow_service
        self.store = Store(path)
        self.inboxes: dict[tuple[str, str], Inbox] = {}
        self.shadows: dict[str, Shadow] = {}
        self.latencies: deque[tuple[str, float]] = deque(maxlen=200_000)
        self.connected = False
        self.malformed = 0
        self.started = time.time()
        self._queue: queue.Queue[tuple[str, bytes, float] | None] = queue.Queue(maxsize=50_000)
        self._stop = threading.Event()
        self._worker = threading.Thread(target=self._work, daemon=True)
        self._keeper = threading.Thread(target=self._keep_connected, daemon=True)
        self.client = broker.client("ingest")
        self.client.on_connect = self._on_connect
        self.client.on_disconnect = self._on_disconnect
        self.client.on_message = self._on_message

    def start(self) -> None:
        self._worker.start()
        self._keeper.start()

    def stop(self) -> None:
        self._stop.set()
        self._queue.put(None)
        self._worker.join(5)
        self.client.disconnect()
        self._keeper.join(5)
        self.store.close()

    def _keep_connected(self) -> None:
        wait = 0.5
        while not self._stop.is_set():
            try:
                self.client.connect(self._broker.host, self._broker.port, self._broker.keepalive)
                self.client.loop_forever(retry_first_connection=False)
                wait = 0.5
            except OSError as exc:
                log_json("connect_failed", worker="ingest", error=type(exc).__name__)
            self.connected = False
            self._stop.wait(wait)
            wait = min(10.0, wait * 2)

    def _on_connect(self, client: Client, _u: Any, _f: Any, reason: Any, _p: Any) -> None:
        if reason.is_failure:
            log_json("refused", worker="ingest", reason=str(reason))
            return
        topics = [("vi/+/telemetry", 1)]
        if self._serve_shadows:
            topics += [
                (self._broker.shadow_topic("+", "update"), 1),
                (self._broker.shadow_topic("+", "get"), 1),
            ]
        client.subscribe(topics)
        self.connected = True
        log_json("connected", worker="ingest")

    def _on_disconnect(self, *_: Any) -> None:
        self.connected = False

    def _on_message(self, _c: Client, _u: Any, m: MQTTMessage) -> None:
        # Never block the network thread. A full queue drops the message, which is safe: it was
        # not acknowledged, so the vehicle will send it again.
        try:
            self._queue.put_nowait((m.topic, bytes(m.payload), time.time()))
        except queue.Full:
            log_json("queue_full", worker="ingest")

    def _work(self) -> None:
        while True:
            first = self._queue.get()
            if first is None:
                return
            items, deadline = [first], time.monotonic() + BATCH_WAIT_S
            while len(items) < BATCH and (left := deadline - time.monotonic()) > 0:
                try:
                    item = self._queue.get(timeout=left)
                except queue.Empty:
                    break
                if item is None:
                    self._queue.put(None)
                    break
                items.append(item)
            try:
                self._handle(items)
            except sqlite3.Error as exc:  # not acknowledged, so it will come again
                log_json("database_error", error=str(exc))

    def _handle(self, items: list[tuple[str, bytes, float]]) -> None:
        batch: list[tuple[Envelope, float]] = []
        for topic, payload, at in items:
            if topic.startswith(self._broker.shadow_prefix):
                vehicle, _, what = topic[len(self._broker.shadow_prefix) + 1 :].split("/", 2)
                self._shadow(vehicle, what, payload)
                continue
            try:
                batch.append((decode(payload, topic.split("/")[1]), at))
            except ValueError as exc:
                self.malformed += 1
                log_json("malformed", topic=topic, reason=str(exc)[:120])
        if not batch:
            return
        for e, _ in batch:  # after a restart, learn from the database what was already stored
            key = (e.message.vehicle, e.boot)
            if key not in self.inboxes:
                inbox = self.inboxes[key] = Inbox()
                for seq in self.store.seen(*key):
                    inbox.accept(seq)
        self.store.save(batch)
        now = time.time()
        acks: defaultdict[tuple[str, str], list[int]] = defaultdict(list)
        for e, _ in batch:
            key = (e.message.vehicle, e.boot)
            if self.inboxes[key].accept(e.message.seq, e.oldest):
                self.latencies.append((key[0], now - e.message.created))
                if e.message.kind == "alert":
                    log_json("alert", vehicle=key[0], **e.message.body)
            acks[key].append(e.message.seq)
        for (vehicle, boot), seqs in acks.items():
            self.client.publish(ack_topic(vehicle), json.dumps({"boot": boot, "seqs": seqs}), qos=1)

    def _shadow(self, vehicle: str, what: str, payload: bytes) -> None:
        if vehicle not in self.shadows:
            self.shadows[vehicle] = self.store.shadow(vehicle)
        shadow = self.shadows[vehicle]

        def reply(topic: str, body: dict[str, Any]) -> None:
            self.client.publish(self._broker.shadow_topic(vehicle, topic), json.dumps(body), qos=1)

        if what == "get":
            reply("get/accepted", shadow.document())
            return
        try:
            request = json.loads(payload)
            if not isinstance(request, dict):
                raise ValueError("not an object")
            accepted = shadow.update(request, time.time())
        except VersionConflictError:
            reply("update/rejected", {"code": 409, "message": "Version conflict"})
            return
        except ValueError:
            reply("update/rejected", {"code": 400, "message": "Invalid request"})
            return
        self.store.save_shadow(vehicle, shadow)
        reply("update/accepted", accepted)
        if shadow.delta and "desired" in request["state"]:
            reply("update/delta", {"state": shadow.delta, "version": shadow.version})

    def health(self) -> dict[str, Any]:
        boxes = list(self.inboxes.values())
        ms = sorted(x * 1000 for _, x in list(self.latencies))
        accepted = sum(b.accepted for b in boxes)

        def at(q: float) -> float | None:
            return round(ms[min(len(ms) - 1, int(q * len(ms)))], 1) if ms else None

        return {
            "status": "ok" if self.connected else "disconnected",
            "uptime_s": round(time.time() - self.started),
            "vehicles": len({k[0] for k in self.inboxes}),
            "accepted": accepted,
            "duplicates": sum(b.duplicates for b in boxes),
            "out_of_order": sum(b.out_of_order for b in boxes),
            "missing": sum(b.missing for b in boxes),
            "lost": sum(b.lost for b in boxes),
            "malformed": self.malformed,
            "queued": self._queue.qsize(),
            "latency_ms": {"p50": at(0.5), "p95": at(0.95), "p99": at(0.99)},
        }


def serve_health(ingest: Ingest, port: int) -> ThreadingHTTPServer:
    class Handler(BaseHTTPRequestHandler):
        def do_GET(self) -> None:
            body = ingest.health()
            self.send_response(200 if body["status"] == "ok" else 503)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(json.dumps(body).encode())

        def log_message(self, *_: Any) -> None:
            pass

    server = ThreadingHTTPServer(("", port), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


def main() -> None:
    logging.basicConfig(level=logging.INFO, format="%(message)s")
    ingest = Ingest(
        Broker.from_env(),
        os.environ.get("DATABASE_PATH", "telemetry.db"),
        os.environ.get("SHADOW_SERVICE", "local") != "aws",
    )
    ingest.start()
    server = serve_health(ingest, int(os.environ.get("HEALTH_PORT", "8081")))
    try:
        while True:
            time.sleep(10)
            log_json("health", **ingest.health())
    except KeyboardInterrupt:
        pass
    finally:
        server.shutdown()
        ingest.stop()


if __name__ == "__main__":
    main()
