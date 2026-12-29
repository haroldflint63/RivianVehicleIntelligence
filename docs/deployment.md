# Deployment

The site runs on Vercel's free plan: a static Flutter build and one Python function.

```bash
vercel deploy --prod
```

`vercel.json` runs `build.sh`, which installs Flutter 3.29.2 if needed and builds the web app. `api/index.py` serves the FastAPI app, and the root `requirements.txt` lists only what it needs at run time.

| Setting | Value | Why |
|---|---|---|
| `GROQ_API_KEY` | Secret, optional | Turns on the AI. Without it, the copilot answers from vehicle data |
| `maxDuration` | 300 s | Length of one WebSocket connection before the browser is handed to a new one |
| `Content-Security-Policy` | `frame-ancestors 'none'` | Other sites can't embed the page |

Training libraries (XGBoost, scikit-learn) are never deployed. The trained models are `backend/data/models.json`.

## The MQTT side

A serverless function can't hold a broker connection, so the trucks and the ingest worker never run on Vercel. `docker compose up --build` starts them with Mosquitto on one computer. All ports are bound to `127.0.0.1`.

To use **AWS IoT Core** instead, create a thing, certificate and policy for each vehicle yourself, then set `MQTT_HOST`, `MQTT_PORT=8883`, `MQTT_CA`, `MQTT_CERT`, `MQTT_KEY` and `SHADOW_SERVICE=aws`. Nothing in this repository creates cloud resources, and AWS may charge for yours. This path is written from the AWS documentation and has not been run against AWS.

**Traces** are off by default. `OTEL_EXPORTER_OTLP_ENDPOINT=http://jaeger:4318 docker compose --profile tracing up` sends them to Jaeger on port 16686.

All settings are in [`.env.example`](../.env.example).

## After a deploy

1. `GET /api/health` shows the new version.
2. Overview plays, and the truck appears in 3D.
3. Live fleet shows "Live". Break a part and wait for the alert.
4. Ask the copilot for a trip and a chart.
5. Download a PDF report.
6. Run the engineering demo to its report. Satellite Intelligence shows "CelesTrak orbits".

To run the browser tests against the site: `cd e2e && BASE_URL=https://rivian-vehicle-intelligence.vercel.app npm test`.

To roll back, promote the previous deployment in the Vercel dashboard. Nothing is stored, so there are no migrations to undo.

## Rebuilding the committed files

| File | Command |
|---|---|
| `backend/data/models.json`, `model_report.json` | `python ml/train.py` |
| `backend/data/outage_model.json`, `outage_report.json` | `python ml/train_outage.py` |
| `backend/data/network_report.json`, `fleet_network.json` | `python scripts/network_benchmark.py`, `python scripts/fleet_runs.py` |
| `backend/data/load_report.json` | Download `load-report` from a CI run |
| `flutter_app/web/twin/` | `cd flutter_app/twin && npm ci && npm run build` |
| `flutter_app/test/fixtures` | `python scripts/app_fixtures.py` |
| The charger list | `python scripts/refresh_chargers.py` |
