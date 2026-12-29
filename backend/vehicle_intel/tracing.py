"""Optional OpenTelemetry traces. Off unless OTEL_EXPORTER_OTLP_ENDPOINT is set and the `otel`
extra is installed, so the public site carries neither the packages nor the cost."""

import logging
import os
from importlib import import_module

from fastapi import FastAPI

log = logging.getLogger("vehicle_intel")


def enable(app: FastAPI) -> bool:
    """One span for each request, with a child for each call to an outside service."""
    if not os.environ.get("OTEL_EXPORTER_OTLP_ENDPOINT"):
        return False
    try:
        trace = import_module("opentelemetry.trace")
        sdk = import_module("opentelemetry.sdk.trace")
        export = import_module("opentelemetry.sdk.trace.export")
        otlp = import_module("opentelemetry.exporter.otlp.proto.http.trace_exporter")
        resources = import_module("opentelemetry.sdk.resources")
        fastapi = import_module("opentelemetry.instrumentation.fastapi")
        httpx = import_module("opentelemetry.instrumentation.httpx")
    except ImportError:
        log.warning('tracing asked for, but not installed: pip install "vehicle-intel[otel]"')
        return False
    name = os.environ.get("OTEL_SERVICE_NAME", "vehicle-intelligence-api")
    provider = sdk.TracerProvider(resource=resources.Resource.create({"service.name": name}))
    provider.add_span_processor(export.BatchSpanProcessor(otlp.OTLPSpanExporter()))
    trace.set_tracer_provider(provider)
    fastapi.FastAPIInstrumentor.instrument_app(app, excluded_urls="/api/health")
    httpx.HTTPXClientInstrumentor().instrument()
    return True
