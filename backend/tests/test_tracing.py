"""Tracing stays out of the way unless it is asked for, and works when it is."""

import threading
from http.server import BaseHTTPRequestHandler, HTTPServer

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from vehicle_intel import tracing


def test_off_by_default(monkeypatch):
    monkeypatch.delenv("OTEL_EXPORTER_OTLP_ENDPOINT", raising=False)
    assert tracing.enable(FastAPI()) is False


def test_missing_packages_do_not_stop_the_api(monkeypatch):
    monkeypatch.setenv("OTEL_EXPORTER_OTLP_ENDPOINT", "http://localhost:1")

    def none(name):
        raise ImportError(name)

    monkeypatch.setattr(tracing, "import_module", none)
    assert tracing.enable(FastAPI()) is False


def test_a_request_is_exported(monkeypatch):
    trace = pytest.importorskip("opentelemetry.trace")
    pytest.importorskip("opentelemetry.instrumentation.fastapi")
    got: list[bytes] = []

    class Collector(BaseHTTPRequestHandler):
        def do_POST(self):
            got.append(self.rfile.read(int(self.headers["Content-Length"])))
            self.send_response(200)
            self.end_headers()

        def log_message(self, *_):
            pass

    server = HTTPServer(("127.0.0.1", 0), Collector)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    monkeypatch.setenv("OTEL_EXPORTER_OTLP_ENDPOINT", f"http://127.0.0.1:{server.server_port}")
    app = FastAPI()

    @app.get("/api/hello")
    def hello():
        return {}

    assert tracing.enable(app) is True
    TestClient(app).get("/api/hello")
    trace.get_tracer_provider().force_flush()
    server.shutdown()
    assert any(b"/api/hello" in body for body in got)
