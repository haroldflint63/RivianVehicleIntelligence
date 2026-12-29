# API

Interactive docs are at [`/api/docs`](https://rivian-vehicle-intelligence.vercel.app/api/docs). Errors are JSON with a `detail` message that is safe to show. No key is needed.

| Endpoint | Returns | Limit per minute |
|---|---|---|
| `GET /api/health` | Version, charger count, whether an AI key is set | |
| `GET /api/scenarios` | The drives that can be simulated | |
| `GET /api/drives/{scenario}/{seed}` | Readings, alerts, health and forecasts for one drive | |
| `GET /api/drives/{scenario}/{seed}/explain?system=&t=&horizon=` | Why a forecast is what it is | |
| `GET /api/drives/{scenario}/{seed}/telemetry.csv` | The drive as CSV | |
| `GET /api/drives/{scenario}/{seed}/report.pdf?t=` | Health report up to second `t` | |
| `POST /api/telemetry` | Analysis of an uploaded CSV, same format as the export, up to 1 MB. Not stored | 10 |
| `POST /api/chart` | Data for one chart: `line`, `scatter`, `histogram`, `correlation` or `compare_drives` | 60 |
| `GET /api/benchmark` | Test results for the physics detectors | |
| `GET /api/models` | Test results for the early-warning models | |
| `GET /api/places?q=` | US place search | 60 |
| `GET /api/trip` | Up to six plans with stops, cost, confidence, expected connection, and live alerts and closures. `depart_in_hours` uses the forecast for that time | 15 |
| `GET /api/recalls?model=&year=` | NHTSA recalls | 30 |
| `GET /api/complaints?model=&year=&q=` | NHTSA owner complaints. Unverified, and not a failure rate | 30 |
| `POST /api/copilot` | An answer, the tools it used, whether every number was matched, and a chart if one was asked for | 8 |
| `WS /api/live` | The live fleet. See the [protocol](live-protocol.md) | 20 |

### Satellites and connectivity

| Endpoint | Returns | Limit per minute |
|---|---|---|
| `GET /api/satellites/elements?saved=` | Orbits for the whole constellation, and how fresh they are. `saved=true` gives the fixed set that missions use | |
| `GET /api/satellites/outlook?lat=&lon=&hours=&min_elevation=` | Satellites in view, passes and predicted gaps for one place | 60 |
| `GET /api/missions` | Missions, faults that can be injected, and the assumptions for each link | |
| `GET /api/missions/{id}/{seed}` | A whole mission: links, events, messages and four ways of choosing compared | |
| `POST /api/missions/run` | The same with your own faults, weather and priorities | 20 |
| `GET /api/fleet/network?event=` | Twelve trucks through `none`, `broker`, `cellular` or `satellite` trouble | |
| `GET /api/connectivity/report` | Outage model, link choice and MQTT load test results | |

## Example

```bash
curl -s https://rivian-vehicle-intelligence.vercel.app/api/chart \
  -H 'Content-Type: application/json' \
  -d '{"spec": {"kind": "scatter", "signals": ["speed", "motor_temp"]},
       "scenario": "cooling_failure", "seed": 51, "t": 700}'
```

The `spec` is the only thing the copilot can send to draw a chart. Unknown chart types and readings are rejected.
