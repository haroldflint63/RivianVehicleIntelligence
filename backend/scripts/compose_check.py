"""Breaks the running Docker Compose stack on purpose and checks that nothing is lost.

    docker compose up -d --build --wait && python backend/scripts/compose_check.py

Uses only the standard library, because it runs outside the containers.
"""

import json
import subprocess
import time
import urllib.request
from collections.abc import Callable
from typing import Any

OUTAGE_S = 12


def compose(*args: str) -> str:
    return subprocess.run(
        ["docker", "compose", *args], check=True, capture_output=True, text=True
    ).stdout


def health() -> dict[str, Any]:
    try:
        with urllib.request.urlopen("http://localhost:8081", timeout=5) as r:
            return dict(json.load(r))
    except OSError:  # 503 while the broker is away
        return {"status": "disconnected"}


def wait(what: str, ready: Callable[[dict[str, Any]], bool], limit_s: float) -> dict[str, Any]:
    began = time.monotonic()
    while time.monotonic() - began < limit_s:
        h = health()
        if ready(h):
            print(f"{what}: {time.monotonic() - began:.1f} s  {json.dumps(h)}", flush=True)
            return h
        time.sleep(0.5)
    raise SystemExit(f"{what}: not within {limit_s} s. Last: {health()}")


def main() -> None:
    before = wait("telemetry flows", lambda h: h.get("accepted", 0) >= 30, 60)

    shadow = compose(
        "exec", "-T", "broker", "mosquitto_sub", "-t",
        "$aws/things/truck-101/shadow/update/accepted", "-C", "1", "-W", "20",
    )  # fmt: skip
    assert "charge_pct" in shadow, f"unexpected shadow: {shadow!r}"
    print("device shadow answers on the AWS IoT topic names")

    compose("stop", "broker")
    wait("worker notices the outage", lambda h: h["status"] == "disconnected", 40)
    time.sleep(OUTAGE_S)
    compose("start", "broker")

    # Every vehicle makes one message a second, so the backlog is known without asking them.
    expected = before["accepted"] + before["vehicles"] * OUTAGE_S
    after = wait(
        "back and caught up",
        lambda h: h["status"] == "ok" and h["accepted"] >= expected and h["missing"] == 0,
        90,
    )
    assert after["lost"] == 0, after
    print("nothing was lost")


if __name__ == "__main__":
    main()
