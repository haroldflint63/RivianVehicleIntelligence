# One image for the API, the ingest worker and the simulated vehicles.
FROM python:3.12-slim
WORKDIR /srv/backend
COPY backend/pyproject.toml ./
COPY backend/vehicle_intel ./vehicle_intel
COPY backend/workers ./workers
RUN pip install --no-cache-dir ".[mqtt,otel]" uvicorn
COPY backend/data ./data
COPY backend/scripts ./scripts
RUN useradd --system app && mkdir /data && chown app /data ./data
USER app
ENV HOST=0.0.0.0 PORT=8000 DATABASE_PATH=/data/telemetry.db PYTHONUNBUFFERED=1 PYTHONPATH=/srv/backend
EXPOSE 8000
CMD ["python", "scripts/serve.py"]
