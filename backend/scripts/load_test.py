"""Measures response times with many clients at once.

From backend/, with the server running:  python scripts/load_test.py http://localhost:8000
Point it only at a server you run. It uses pages that need no outside service, and different
drives each time so the cache does not hide the work. Expect some 429s: that is the rate limit.
"""

import asyncio
import statistics
import sys
import time

import httpx

CLIENTS, SECONDS = 20, 10


async def main(base: str) -> None:
    times: dict[str, list[float]] = {}
    codes: dict[int, int] = {}
    stop = time.monotonic() + SECONDS

    async def one(client: httpx.AsyncClient, k: int) -> None:
        n = 0
        while time.monotonic() < stop:
            seed = 1000 * k + n
            for name, path in (
                ("drive", f"/api/drives/cooling_failure/{seed}"),
                ("explain", f"/api/drives/cooling_failure/{seed}/explain?system=cooling&t=400"),
                ("scenarios", "/api/scenarios"),
            ):
                start = time.monotonic()
                r = await client.get(base + path)
                times.setdefault(name, []).append((time.monotonic() - start) * 1000)
                codes[r.status_code] = codes.get(r.status_code, 0) + 1
            n += 1

    async with httpx.AsyncClient(timeout=30) as client:
        await asyncio.gather(*(one(client, k) for k in range(CLIENTS)))
    print(f"{CLIENTS} clients for {SECONDS} s: {sum(codes.values()) / SECONDS:.0f} requests/s")
    print("status codes:", dict(sorted(codes.items())))
    for name, ms in times.items():
        p95 = statistics.quantiles(ms, n=20)[-1]
        print(f"{name:10} n={len(ms):5}  median {statistics.median(ms):6.0f} ms  p95 {p95:6.0f} ms")


if __name__ == "__main__":
    asyncio.run(main(sys.argv[1] if len(sys.argv) > 1 else "http://localhost:8000"))
