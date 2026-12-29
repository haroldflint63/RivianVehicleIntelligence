"""Owner complaints filed with NHTSA. They are reports from the public, not verified defects."""

import re
from collections import Counter
from typing import Any

# NHTSA component names, grouped into something a person would look for.
GROUPS: tuple[tuple[str, tuple[str, ...]], ...] = (
    ("Battery and charging", ("PROPULSION", "BATTERY", "CHARG", "FUEL", "ENGINE")),
    ("Electrical", ("ELECTRICAL",)),
    ("Suspension and steering", ("SUSPENSION", "STEERING")),
    ("Brakes", ("BRAKE",)),
    ("Driver assistance", ("LANE", "COLLISION", "CRUISE", "BACK OVER", "SPEED CONTROL")),
    ("Wheels and tires", ("WHEEL", "TIRE")),
    ("Body, seats and glass", ("STRUCTURE", "SEAT", "LATCH", "VISIBILITY", "WIPER", "AIR BAG",
                               "LIGHTING")),
    ("Drivetrain", ("POWER TRAIN",)),
)  # fmt: skip


def groups_for(components: str) -> list[str]:
    text = components.upper()
    return [name for name, words in GROUPS if any(w in text for w in words)] or ["Other"]


def summarise(rows: list[dict[str, Any]]) -> dict[str, Any]:
    by_group: Counter[str] = Counter(g for r in rows for g in r["groups"])
    by_month: Counter[str] = Counter(r["filed"][:7] for r in rows if r["filed"])
    return {
        "total": len(rows),
        "crashes": sum(r["crash"] for r in rows),
        "fires": sum(r["fire"] for r in rows),
        "injuries": sum(r["injuries"] for r in rows),
        "by_group": [{"name": g, "count": n} for g, n in by_group.most_common()],
        "by_month": [{"month": m, "count": by_month[m]} for m in sorted(by_month)],
    }


def search(rows: list[dict[str, Any]], words: str) -> list[dict[str, Any]]:
    wanted = re.findall(r"\w+", words.lower())
    return [
        r for r in rows if all(w in f"{r['components']} {r['summary']}".lower() for w in wanted)
    ]
