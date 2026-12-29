# Vehicle Intelligence

[![CI](https://github.com/haroldflint63/RivianVehicleIntelligence/actions/workflows/ci.yml/badge.svg)](https://github.com/haroldflint63/RivianVehicleIntelligence/actions/workflows/ci.yml)

A simulated electric pickup that finds its own faults with physics, warns early with machine learning, plans real road trips and explains itself.

**[Open the live demo](https://rivian-vehicle-intelligence.vercel.app)**

![Overview: the cooling system turns yellow because the forecast expects an alarm within a minute](docs/overview.png)

> Independent project, not affiliated with Rivian. The trucks are simulated, using published R1T
> mass and range plus my own estimates for everything else.
> Routes, weather, chargers, recalls and complaints are real.

## See it in 60 seconds

1. **Overview.** Press play on the cooling failure. The radiator turns yellow at about 6:20 (forecast), then red at 7:18 (alarm).
2. **Maintenance.** See which readings pushed the forecast up, and how often forecasts like it came true.
3. **Live fleet.** Break a tire on any of 12 streaming trucks and wait for it to be caught.
4. **Copilot.** Ask "Graph motor temperature against speed", then "Can I make it from San Francisco to Truckee?"
5. **Model performance.** See where the machine learning helps, and where a straight line is just as good.

## What it does

- **Finds faults by comparing each sensor with physics.** A motor that is hot because it is climbing is fine. A motor hotter than the climb explains has a cooling problem.
- **Warns before the alarm.** XGBoost estimates the chance that a physics alarm fires in the next 30 to 120 seconds. It can't raise or silence an alarm.
- **Shows its reasons.** Every forecast comes with exact SHAP values, other possible causes and a next step.
- **Streams 12 trucks over one WebSocket.** If the server dies, another carries on from the same second, with no database.
- **Plans real trips** on real roads, hills, forecast weather and 8,521 fast chargers, and compares four ways to drive them.
- **Answers questions with checked numbers.** The copilot must look facts up, and code checks every number in its answer. It can draw charts, but only from a fixed set of chart types.
- **Also:** a 3D truck with x-ray, exploded and heat views, CSV import and export, PDF health reports, voice questions, and NHTSA recalls and complaints.

## Does it work?

The simulator knows what it broke and when, so everything can be graded on drives that were never used for tuning.

**Physics alarms**, on 1,400 drives:

| | First version (z-score) | Current (physics) |
|---|---|---|
| Faults correctly named | 25% | **87%** |
| False alarms per hour | 40.7 | **0.03** |

**Early warnings**, 60 seconds ahead, on 1,100 other drives. Scores are average precision, where 1 is perfect:

| System | XGBoost | Straight-line trend | Typical head start in the app |
|---|---|---|---|
| Motor cooling | 0.997 | 0.988 | 58 s |
| Tires | 0.868 | 0.836 | 38 s |
| Battery | 0.640 | 0.554 | 22 s |

The machine learning earns its place mainly on battery faults. For cooling, a trend line is nearly as good, and at 30 seconds it is slightly better. [How the models were built and tested](docs/machine-learning.md).

**What it misses:** the physics alarms miss about a quarter of cooling and battery faults. A more sensitive setting finds 98% of cooling faults but gives nine times as many false alarms. I chose fewer false alarms, because drivers stop trusting an alarm that is often wrong.

**What this doesn't prove:** the simulator, detectors and training data share the same equations. Real vehicle data would be harder.

![Trip planner with four options, route, charging stop and confidence band](docs/trip.png)

## How it works

```mermaid
flowchart LR
  UI[Flutter web app<br/>+ three.js truck] -->|scenario + seed| API[FastAPI on Vercel]
  UI <-->|WebSocket| LIVE[Live fleet] --> SIM
  API --> SIM[Seeded simulator] --> DET[Physics detectors] --> ML[Early-warning models<br/>+ SHAP]
  API --> TRIP[Trip planner] --> EXT[OSRM, Open-Meteo,<br/>charger snapshot]
  API --> COP[Copilot] -->|tools| DET & ML & TRIP & NHTSA
  COP --> GROQ[Groq models]
```

| Read more | |
|---|---|
| [Engineering decisions](docs/engineering-decisions.md) | What I chose, what it cost, and what I left out |
| [Architecture](docs/architecture.md) | How the parts fit, and what happens when one fails |
| [Machine learning](docs/machine-learning.md) | Data, leakage rules, results, limits |
| [API](docs/api.md), [live protocol](docs/live-protocol.md) | Endpoints and the WebSocket |
| [Testing](docs/testing.md) | What is tested, and what isn't |
| [Deployment](docs/deployment.md), [data storage](docs/database.md), [design system](docs/design-system.md) | |

## Run it

Needs Python 3.12+ and Flutter 3.29.

```bash
cd flutter_app && flutter build web --no-web-resources-cdn && cd ../backend
python -m venv .venv && source .venv/bin/activate
pip install -e ".[dev]"
python scripts/serve.py        # http://localhost:8000, API docs at /api/docs
```

The copilot's AI is optional: copy `.env.example` to `.env` and add a free [Groq](https://console.groq.com) key.

```bash
pytest                                      # engine tests and quality gates
python scripts/benchmark.py                 # reproduce the physics table, takes seconds
pip install -e ".[ml]" && python ml/train.py   # retrain and re-test the models, about a minute
cd ../flutter_app && flutter test           # app tests
cd ../e2e && npm install && npm test        # browser tests, with the server running
```

## Limits

- Live trucks run at ten times real speed, for one simulated hour. Resuming works by recomputing the simulation, which real trucks would replace with a stored event log.
- The motor, battery and drag values are estimates tuned so that 60 mph matches the published 314-mile range.
- Trips ignore traffic, charger outages and towing. Charging cost assumes one price everywhere.
- The copilot check covers numbers, not wording. The server sends the real alert list with every question and adds any active fault the answer leaves out.
- The free AI quota is about 300 requests a day, and a question takes two or three. When it runs out, answers come straight from the vehicle data and say so.
- OSRM and Open-Meteo are free public services with no uptime promise. When one is down, the app says which.

## Data

[OSRM](https://project-osrm.org) and [OpenStreetMap](https://www.openstreetmap.org/copyright) (routes and map), [Open-Meteo](https://open-meteo.com) (weather, elevation, place search), [US DOE Alternative Fuel Stations](https://afdc.energy.gov/stations) (chargers), [NHTSA](https://www.nhtsa.gov/recalls) (recalls and complaints). The truck model is my own; it is drawn with [three.js](https://threejs.org) (MIT). Barlow font under the [SIL Open Font License](flutter_app/assets/fonts/OFL.txt). Code is [MIT](LICENSE).
