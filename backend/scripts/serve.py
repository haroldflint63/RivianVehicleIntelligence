"""Runs the API and the built web app on one port, the way production does.

From backend/:  python scripts/serve.py   then open http://localhost:8000
"""

import os
import sys
from pathlib import Path

import uvicorn
from fastapi.staticfiles import StaticFiles

BACKEND = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(BACKEND))

env = BACKEND / ".env"
if env.exists():
    for line in env.read_text().splitlines():
        key, sep, value = line.partition("=")
        if sep and not key.startswith("#"):
            os.environ.setdefault(key.strip(), value.strip())

from vehicle_intel.app import app  # noqa: E402

web = BACKEND.parent / "flutter_app" / "build" / "web"
if (web / "index.html").exists():
    app.mount("/", StaticFiles(directory=web, html=True))
else:
    print("No web build found, serving the API only. Run: flutter build web")

if __name__ == "__main__":
    host = os.environ.get("HOST", "127.0.0.1")
    uvicorn.run(app, host=host, port=int(os.environ.get("PORT", "8000")))
