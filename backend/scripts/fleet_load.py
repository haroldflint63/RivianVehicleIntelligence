"""Measures how fast telemetry gets from many vehicles, through a real MQTT broker, to disk.

    python scripts/fleet_load.py --vehicles 12 50 100 500 --broker mosquitto

Needs a broker at MQTT_HOST and MQTT_PORT. Every vehicle has its own MQTT connection and sends one
message a second. Halfway through each run a tenth of the vehicles are cut off for three seconds,
to see that nothing is lost. Latency runs from creating a message to committing it to the database,
on one machine, so it leaves out any radio network. Results go to data/load_report.json.
"""

import argparse
import json
import os
import platform
import resource
import selectors
import sys
import tempfile
import threading
import time
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from vehicle_intel.delivery import Priority  # noqa: E402
from vehicle_intel.simulator import SCENARIOS, simulate  # noqa: E402
from workers.common import Broker  # noqa: E402
from workers.ingest import Ingest  # noqa: E402
from workers.vehicle import VehicleLink, telemetry_body  # noqa: E402


class Network(threading.Thread):
    """Runs the network side of many MQTT clients on one thread instead of one thread each."""

    def __init__(self, links: list[VehicleLink]) -> None:
        super().__init__(daemon=True)
        self.links, self.stop = links, threading.Event()

    def run(self) -> None:
        while not self.stop.is_set():
            with selectors.DefaultSelector() as sel:
                for link in self.links:
                    if (sock := link.client.socket()) is not None:
                        want = selectors.EVENT_READ
                        want |= selectors.EVENT_WRITE if link.client.want_write() else 0
                        sel.register(sock, want, link)
                    link.client.loop_misc()
                if not sel.get_map():
                    time.sleep(0.01)
                    continue
                for key, mask in sel.select(0.005):
                    if mask & selectors.EVENT_READ:
                        key.data.client.loop_read()
                    if mask & selectors.EVENT_WRITE:
                        key.data.client.loop_write()


def measure(vehicles: int, seconds: int, broker: Broker) -> dict[str, Any]:
    bodies = [telemetry_body(r) for r in simulate(SCENARIOS["normal"], 1, seconds + 1)]
    with tempfile.TemporaryDirectory() as folder:
        ingest = Ingest(broker, f"{folder}/load.db")
        ingest.start()
        links = [VehicleLink(f"load-{i}", broker, threaded=False) for i in range(vehicles)]
        net = Network(links)
        net.start()
        began = time.monotonic()
        while not (ingest.connected and all(x.connected for x in links)):
            for link in links:
                link.connect_if_due()
            time.sleep(0.02)
            if time.monotonic() - began > 30:
                raise SystemExit(f"only {sum(x.connected for x in links)} vehicles connected")
        connect_s = time.monotonic() - began

        cut = links[: max(1, vehicles // 10)]
        start, busy = time.monotonic(), time.process_time()
        slots = seconds * 20
        for slot in range(slots):  # spread each second's messages out, as real vehicles would
            second, part = divmod(slot, 20)
            if slot == slots // 2:
                for link in cut:
                    link.client.disconnect()
                    link._retry_at = time.time() + 3
            for i in range(part, vehicles, 20):
                links[i].outbox.add(time.time(), Priority.ROUTINE, "telemetry", bodies[second])
                links[i].send_due()
            for link in cut:
                link.connect_if_due()
            time.sleep(max(0.0, start + (slot + 1) / 20 - time.monotonic()))
        sending_s, cpu = time.monotonic() - start, time.process_time() - busy
        while any(len(x.outbox) for x in links) and time.monotonic() - start < seconds + 20:
            for link in links:
                link.connect_if_due()
                link.send_due()
            time.sleep(0.05)
        health = ingest.health()
        stored = ingest.store.count()
        net.stop.set()
        net.join(2)
        for link in links:
            link.close()
        ingest.stop()
    away = {x.vehicle for x in cut}
    steady = sorted(x * 1000 for vehicle, x in ingest.latencies if vehicle not in away)
    return {
        "vehicles": vehicles,
        "seconds": seconds,
        "sent": vehicles * seconds,
        "stored": stored,
        "messages_per_s": round(vehicles * seconds / sending_s, 1),
        "latency_ms": health["latency_ms"],
        "latency_ms_always_connected": {
            f"p{q}": round(steady[int(q / 100 * len(steady))], 1) for q in (50, 95, 99)
        },
        "duplicates": health["duplicates"],
        "lost": vehicles * seconds - stored,
        "cut_off": len(cut),
        "connect_s": round(connect_s, 2),
        "client_cpu_share": round(cpu / sending_s, 2),
    }


def main() -> None:
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--vehicles", type=int, nargs="+", default=[12, 50, 100, 500])
    p.add_argument("--seconds", type=int, default=12)
    p.add_argument("--broker", default="unknown", help="name and version, for the report")
    p.add_argument("--out", type=Path, default=ROOT / "data" / "load_report.json")
    a = p.parse_args()
    soft, hard = resource.getrlimit(resource.RLIMIT_NOFILE)
    if soft < 4096:
        top = 4096 if hard == resource.RLIM_INFINITY else min(4096, hard)
        resource.setrlimit(resource.RLIMIT_NOFILE, (top, hard))
    broker = Broker.from_env()
    runs = []
    for n in a.vehicles:
        runs.append(measure(n, a.seconds, broker))
        print(json.dumps(runs[-1]), flush=True)
    report = {
        "measured_at": datetime.now(UTC).isoformat(timespec="seconds"),
        "environment": {
            "broker": a.broker,
            "machine": os.environ.get("LOAD_MACHINE", platform.platform()),
            "cpus": os.cpu_count(),
            "python": platform.python_version(),
            "note": "Vehicles, broker, worker and database share one machine.",
        },
        "runs": runs,
    }
    a.out.write_text(json.dumps(report, indent=1) + "\n")
    if any(r["lost"] for r in runs):
        raise SystemExit("messages were lost")


if __name__ == "__main__":
    main()
