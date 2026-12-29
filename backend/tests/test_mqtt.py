"""The vehicle and the ingest worker, talking through a real MQTT broker on this machine."""

import asyncio
import json
import socket
import threading
import time

import pytest
from amqtt.broker import Broker as Amqtt

from vehicle_intel.delivery import Message, Priority
from workers.common import Broker, decode, encode, telemetry_topic
from workers.ingest import Ingest, Store
from workers.vehicle import VehicleLink


class LocalBroker:
    """A broker in a thread, which tests can stop and start again."""

    def __init__(self):
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            self.port = s.getsockname()[1]
        self.loop = asyncio.new_event_loop()
        threading.Thread(target=self.loop.run_forever, daemon=True).start()
        self.start()

    def _run(self, coroutine):
        return asyncio.run_coroutine_threadsafe(coroutine, self.loop).result(15)

    def start(self):
        async def go():
            self.broker = Amqtt(
                {
                    "listeners": {"default": {"type": "tcp", "bind": f"127.0.0.1:{self.port}"}},
                    "plugins": {
                        "amqtt.plugins.authentication.AnonymousAuthPlugin": {
                            "allow_anonymous": True
                        }
                    },
                }
            )
            await self.broker.start()

        self._run(go())

    def stop(self):
        self._run(self.broker.shutdown())

    def close(self):
        self.loop.call_soon_threadsafe(self.loop.stop)


@pytest.fixture
def broker():
    b = LocalBroker()
    yield b
    b.stop()
    b.close()


def wait_for(condition, seconds=15, tick=None):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        if tick:
            tick()
        if condition():
            return
        time.sleep(0.05)
    pytest.fail("timed out")


@pytest.fixture
def system(broker, tmp_path):
    where = Broker("127.0.0.1", broker.port, keepalive=5, shadow_prefix="things")
    ingest = Ingest(where, str(tmp_path / "t.db"))
    ingest.start()
    wait_for(lambda: ingest.connected)
    truck = VehicleLink("truck-1", where)

    def tick():
        truck.connect_if_due()
        truck.send_due()

    wait_for(lambda: truck.connected, tick=tick)
    yield broker, ingest, truck, tick, where
    truck.close()
    ingest.stop()


def test_nothing_is_lost_when_the_broker_goes_away(system):
    broker, ingest, truck, tick, _ = system
    for i in range(30):
        truck.outbox.add(time.time(), Priority.ROUTINE, "telemetry", {"i": i})
    wait_for(lambda: len(truck.outbox) == 0, tick=tick)

    broker.stop()
    wait_for(lambda: not truck.connected)
    for i in range(200):
        truck.outbox.add(time.time(), Priority.ROUTINE, "telemetry", {"i": 30 + i})
    alert = truck.outbox.add(time.time(), Priority.CRITICAL, "alert", {"title": "Hot motor"})
    assert truck.outbox.due(0, 1) == [] or truck.outbox.due(time.time(), 1)[0].seq == alert.seq
    broker.start()
    wait_for(lambda: len(truck.outbox) == 0, 30, tick)

    health = ingest.health()
    assert health["accepted"] == 231 == ingest.store.count()
    assert health["lost"] == health["missing"] == 0
    assert truck.reconnects == 2


def test_a_repeated_message_is_stored_once(system):
    _, ingest, truck, tick, _ = system
    m = truck.outbox.add(time.time(), Priority.ROUTINE, "telemetry", {})
    wait_for(lambda: len(truck.outbox) == 0, tick=tick)
    for _ in range(3):
        truck.client.publish(telemetry_topic("truck-1"), encode(m, truck.boot, 1), qos=1)
    wait_for(lambda: ingest.health()["duplicates"] == 3)
    assert ingest.store.count() == 1


def test_restarted_worker_remembers_what_it_stored(system, tmp_path):
    _, ingest, truck, tick, where = system
    m = truck.outbox.add(time.time(), Priority.ROUTINE, "telemetry", {})
    wait_for(lambda: len(truck.outbox) == 0, tick=tick)
    ingest.client.disconnect()
    again = Ingest(where, str(tmp_path / "t.db"))
    again._handle([(telemetry_topic("truck-1"), encode(m, truck.boot, 1), time.time())])
    assert again.store.count() == 1
    assert again.health()["duplicates"] == 1
    again.store.close()


def test_the_cloud_can_change_a_setting(system):
    _, ingest, truck, _, where = system
    ask = {"state": {"desired": {"report_every_s": 10}}}
    truck.client.publish(where.shadow_topic("truck-1", "update"), json.dumps(ask), qos=1)
    wait_for(lambda: ingest.shadows.get("truck-1") and ingest.shadows["truck-1"].version == 2)
    assert truck.settings == {"report_every_s": 10}
    assert ingest.shadows["truck-1"].delta == {}


def test_malformed_messages_are_counted_not_fatal(system):
    _, ingest, truck, tick, where = system
    for bad in (b"{", b"[]", b'{"v":1}', b"\xff"):
        truck.client.publish(telemetry_topic("truck-1"), bad, qos=1)
    truck.client.publish(where.shadow_topic("truck-1", "update"), "[]", qos=1)
    wait_for(lambda: ingest.malformed == 4)
    truck.outbox.add(time.time(), Priority.ROUTINE, "telemetry", {})
    wait_for(lambda: len(truck.outbox) == 0, tick=tick)


def test_a_vehicle_cannot_speak_for_another():
    m = Message("truck-2", 1, 0.0, Priority.ROUTINE, "telemetry", {})
    with pytest.raises(ValueError, match="malformed"):
        decode(encode(m, "b", 1), "truck-1")
    assert decode(encode(m, "b", 1), "truck-2").message == m


def test_shadow_survives_a_restart(tmp_path):
    store = Store(str(tmp_path / "s.db"))
    shadow = store.shadow("a")
    shadow.update({"state": {"desired": {"x": 1}, "reported": {"y": 2}}}, 5.0)
    store.save_shadow("a", shadow)
    assert store.shadow("a").document() == shadow.document()
    store.close()


def test_aws_settings_come_from_the_environment(monkeypatch):
    monkeypatch.setenv("MQTT_HOST", "example-ats.iot.us-west-2.amazonaws.com")
    monkeypatch.setenv("MQTT_PORT", "8883")
    b = Broker.from_env()
    assert (b.host, b.port, b.cert) == ("example-ats.iot.us-west-2.amazonaws.com", 8883, None)
