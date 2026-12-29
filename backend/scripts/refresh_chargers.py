"""Rebuilds data/dc_fast_chargers.json.gz from the US Department of Energy's public
Alternative Fuel Stations data. The snapshot is committed so trip planning needs no API key
and cannot be rate limited. Run from backend/:  python scripts/refresh_chargers.py
"""

import argparse
import gzip
import json
import os
from datetime import UTC, datetime
from pathlib import Path

import httpx

URL = "https://developer.nlr.gov/api/alt-fuel-stations/v1.json"
OUT = Path(__file__).resolve().parents[1] / "data" / "dc_fast_chargers.json.gz"
MIN_KW = 100


def main() -> None:
    p = argparse.ArgumentParser()
    p.add_argument("--from-file", type=Path, help="use an already downloaded response")
    a = p.parse_args()
    if a.from_file:
        raw = json.loads(a.from_file.read_text())
    else:
        r = httpx.get(
            URL,
            params={
                "api_key": os.environ.get("NLR_API_KEY", "DEMO_KEY"),
                "fuel_type": "ELEC",
                "ev_charging_level": "dc_fast",
                "country": "US",
                "status": "E",
                "access": "public",
                "limit": "all",
            },
            timeout=180,
        )
        r.raise_for_status()
        raw = r.json()

    rows = []
    for s in raw["fuel_stations"]:
        ports, kw = 0, 0.0
        for unit in s.get("ev_charging_units") or []:
            ccs = (unit.get("connectors") or {}).get("J1772COMBO") or {}
            if unit.get("charging_level") == "dc_fast" and ccs.get("port_count"):
                ports += ccs["port_count"]
                kw = max(kw, ccs.get("power_kw") or 0.0)
        if ports and kw >= MIN_KW:
            rows.append(
                [
                    round(s["latitude"], 5),
                    round(s["longitude"], 5),
                    round(kw),
                    ports,
                    s["station_name"],
                    s["ev_network"],
                    f"{s['city']}, {s['state']}",
                ]
            )
    if len(rows) < 5000:
        raise SystemExit(f"Only {len(rows)} stations; refusing to replace the snapshot.")
    rows.sort()
    payload = {"updated": datetime.now(UTC).date().isoformat(), "stations": rows}
    body = json.dumps(payload, separators=(",", ":"), ensure_ascii=False).encode()
    OUT.write_bytes(gzip.compress(body, 9, mtime=0))
    print(f"{len(rows)} stations, {OUT.stat().st_size // 1024} KB")


if __name__ == "__main__":
    main()
