# Vehicle Intelligence

[![CI](https://github.com/haroldflint63/RivianVehicleIntelligence/actions/workflows/ci.yml/badge.svg)](https://github.com/haroldflint63/RivianVehicleIntelligence/actions/workflows/ci.yml)

A live fleet of simulated electric pickups that find their own faults, plan real road trips and explain themselves.

**[Open the live demo](https://rivian-vehicle-intelligence.vercel.app)**. Pick a truck, break its coolant pump and watch the detectors catch it.

![Live fleet with a motor cooling fault on one truck and the copilot explaining it](docs/live.png)

> Independent project, not affiliated with Rivian. The trucks are simulated, using published R1T
> mass and range plus my own estimates for everything else.
> Routes, weather, chargers and recalls are real.

## What it does

- **Streams 12 trucks over one WebSocket.** You can break a part on any of them. If the server dies mid-stream, another one carries on from the same second, with no database.
- **Finds faults by comparing each sensor with physics.** A motor that is hot because it is climbing is fine. A motor hotter than the climb explains has a cooling problem.
- **Tells a broken sensor from a broken motor.** A jump faster than the motor could physically heat up is blamed on the sensor.
- **Plans real trips.** It uses real roads, elevation, weather and 8,521 fast chargers, and says how confident it is.
- **Answers questions with checked numbers.** The AI copilot must look facts up, and code checks every number in its answer. If a new alert makes an answer out of date, the answer says so.

## Does the detection work?

The simulator knows what it broke and when, so detectors can be graded. These are 1,400 simulated drives with random fault severity, none of them used for tuning:

| | First version (z-score) | Current (physics) |
|---|---|---|
| Faults correctly named | 25% | **87%** |
| False alarms per hour | 40.7 | **0.03** |

The first version alarmed on every healthy drive. CI fails if a change drops the current version below 80% or above 0.15 false alarms per hour.

**What it misses:** about a quarter of cooling and battery faults. A more sensitive setting finds 98% of cooling faults but gives nine times as many false alarms. I chose fewer false alarms, because drivers stop trusting an alarm that is often wrong. The Accuracy page shows the full trade-off.

**What this doesn't prove:** the simulator and detectors share the same equations. Each simulated truck varies and its sensors are noisy, but real vehicle data would be harder.

![Trip planner with route, charging stop and confidence band](docs/trip.png)

## How it works

```mermaid
flowchart LR
  UI[Flutter web app] -->|scenario + seed| API[FastAPI on Vercel]
  UI <-->|WebSocket| LIVE[Live fleet] --> SIM
  API --> SIM[Seeded simulator] --> DET[Physics detectors]
  API --> TRIP[Trip planner]
  API --> COP[Copilot] -->|tools| DET & TRIP & NHTSA
  TRIP --> OSRM[OSRM routes] & METEO[Open-Meteo] & CH[(Charger snapshot)]
  COP --> GROQ[Groq models]
```

| Decision | Why |
|---|---|
| A drive is a pure function of scenario and seed | The first version streamed from an always-on server. The free host suspended it and the demo died. Now any serverless instance can rebuild any drive, and every bug can be replayed. |
| Live sessions are kept in the browser | Serverless cuts connections every few minutes. The browser sends back its last timestamp and the faults it added, and any server can rebuild the rest. See the [protocol](docs/live-protocol.md). |
| The copilot gets a seed, never sensor values | The server recomputes the drive, so a browser can't feed the AI invented data. |
| No AI in fault detection | Safety logic should be testable and work offline. The model only explains results. |
| Three models tried in order | Each has its own free quota. If all fail, the answer comes straight from the vehicle data. |
| Charge stops chosen by dynamic programming | Finds the fastest set of stops that keeps the reserve even on a bad day (90th percentile energy use). |
| Charger list committed as a snapshot | No key, no rate limit. The cost is that new chargers need a [refresh](backend/scripts/refresh_chargers.py). |

### Detectors

| Fault | Method | Code |
|---|---|---|
| Motor cooling | Thermal model running beside the sensor, CUSUM on the gap | [`MotorThermalMonitor`](backend/vehicle_intel/detectors.py) |
| Temperature sensor | Rejects changes faster than the motor's heat capacity allows | same |
| Tire leak | Each tire against the other three, so warm-up cancels out | `TirePressureMonitor` |
| Battery resistance | Weighted regression of voltage sag on current, corrected for temperature | `PackResistanceMonitor` |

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
pytest                          # engine tests and the detection gate
python scripts/benchmark.py     # reproduce the table above, takes seconds
python evals/copilot_eval.py    # 15 live copilot questions, needs a key
cd ../flutter_app && flutter test
```

## Limits

- Live trucks run at ten times real speed, for one simulated hour. Resuming works by recomputing the simulation, which real trucks would replace with a stored event log.
- The motor, battery and drag values are estimates tuned so that 60 mph matches the published 314-mile range.
- Trips ignore traffic, charger outages and towing. Weather is current, not forecast for arrival time.
- The copilot check covers numbers, not wording. To limit invented problems, the server sends the real alert list with every question and adds any active fault the answer leaves out.
- The rate limit is per server instance, so it slows abuse but isn't a hard cap.
- OSRM and Open-Meteo are free public services with no uptime promise. When one is down, the app says which.

## Data

[OSRM](https://project-osrm.org) and [OpenStreetMap](https://www.openstreetmap.org/copyright) (routes and map), [Open-Meteo](https://open-meteo.com) (weather, elevation, place search), [US DOE Alternative Fuel Stations](https://afdc.energy.gov/stations) (chargers), [NHTSA](https://www.nhtsa.gov/recalls) (recalls). Barlow font under the [SIL Open Font License](flutter_app/assets/fonts/OFL.txt). Code is [MIT](LICENSE).
