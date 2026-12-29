"""Vercel entry point. All the code lives in backend/vehicle_intel."""

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "backend"))

from vehicle_intel.app import app  # noqa: E402

__all__ = ["app"]
