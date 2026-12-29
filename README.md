# Vehicle Intelligence

[![CI](https://github.com/haroldflint63/RivianVehicleIntelligence/actions/workflows/ci.yml/badge.svg)](https://github.com/haroldflint63/RivianVehicleIntelligence/actions/workflows/ci.yml)

A simulated fleet of electric trucks that find their own faults, stay connected by switching between cellular and satellites, and keep their messages safe through an outage.

**[Open the live demo](https://rivian-vehicle-intelligence.vercel.app)**

![Engineering demo: after 91 seconds offline, the truck has sent its 111 stored messages over a satellite link](docs/demo.png)

> Independent project, not affiliated with Rivian or Amazon. The trucks, their radio links and their
> faults are simulated. Satellite orbits, routes, weather, road closures, chargers, recalls and
> complaints are real. A satellite overhead does not mean Amazon Leo offers service there.

## See it in 60 seconds

Press **Run Engineering Demo**. In one minute a truck:

1. drives into the mountains while real Amazon Leo orbits pass overhead,
2. predicts that cellular is about to drop and moves to a satellite link first,
3. gets an early warning about its motor, then loses every link just as the alarm fires,
4. stores 111 messages, reconnects, sends the alarm first and catches up in 2 seconds.

Then open the **Simulation Lab** and break something yourself, at any second. The same run number always gives the same result.

| Also worth a look | |
|---|---|
| **Satellite Intelligence** | 3D globe of about 450 satellites. Run time at 300×, or jump to a pass |
| **Network Operations** | Twelve trucks through a broker outage, minute by minute |
| **Overview** | A 3D truck whose cooling system turns yellow (forecast) before it turns red (alarm) |
| **Trip planner** | Real roads, weather alerts, closures and chargers, compared six ways |
| **Copilot** | Ask "What if the satellite link fails now?" |

![Satellite Intelligence: satellites a truck in Los Angeles can see, with one selected](docs/satellites.png)

## What it does

- **Tracks satellites.** SGP4 turns public CelesTrak orbits into positions, passes and gaps. Tests hold it to [Skyfield](https://rhodesmill.org/skyfield/) within 0.02° and 2 seconds.
- **Chooses a link.** Each second it scores 5G, LTE, Wi-Fi and satellite on latency, loss, bandwidth, power and signal. It waits before switching, so it doesn't flap.
- **Keeps messages through an outage.** Sequence numbers, storage on the truck, alerts first, backoff, and a confirmation only after the database has saved it.
- **Speaks real MQTT.** The same protocol code runs in the simulator and against a Mosquitto broker, with AWS IoT Core topic names and device shadows.
- **Finds faults by comparing each sensor with physics.** A motor that is hot because it is climbing is fine. A motor hotter than the climb explains has a cooling problem.
- **Warns before the alarm.** XGBoost estimates the chance that a physics alarm fires in the next 30 to 120 seconds. It can't raise or silence an alarm.
- **Shows its reasons.** Every forecast comes with exact SHAP values, other possible causes and a next step.
- **Streams 12 trucks over one WebSocket.** If the server dies, another carries on from the same second, with no database.
- **Plans real trips** on real roads, hills, forecast weather and 8,521 fast chargers, and compares six ways to drive them. Weather alerts and California road closures are checked live.
- **Answers questions with checked numbers.** The copilot must look facts up, and code checks every number in its answer. It can draw charts, but only from a fixed set of chart types.
- **Also:** a 3D truck with x-ray, exploded and heat views, CSV import and export, PDF health reports, voice questions, and NHTSA recalls and complaints.

## Does it work?

### Measured, on real software

`docker compose up` runs trucks, a Mosquitto broker, an ingest worker and a database. CI starts that stack, stops the broker for at least 12 seconds, starts it again and fails if one message is lost. Then it runs a load test, cutting off one truck in ten:

| Trucks | Messages | Lost | P50 | P95 | P99 |
|---|---|---|---|---|---|
| 12 | 144 | 0 | 52 ms | 53 ms | 54 ms |
| 50 | 600 | 0 | 52 ms | 54 ms | 55 ms |
| 100 | 1,200 | 0 | 21 ms | 54 ms | 55 ms |
| 500 | 6,000 | 0 | 21 ms | 22 ms | 24 ms |

This is the time from sending a reading to its confirmation, after the database commit, for trucks that stayed connected. It ran on a GitHub Actions machine with 4 processors, all on one computer, so it includes no real network. Each run lasted 12 seconds.

### Simulated

The simulator knows what it broke and when, so everything below can be graded on drives that were never used for tuning.

**Choosing a link**, on 280 drives over seven roads:

| | Mean time offline | Drives never offline |
|---|---|---|
| Cellular only | 275 s | 0 |
| Satellite, after cellular dies | 91 s | 0 |
| Score every link | 82 s | 51 |
| Score, and act on predictions | **81 s** | **73** |

The satellite does most of the work. Predicting outages helped on 83 drives and hurt on 48. The predictor announced 482 of 488 outages, typically 20 seconds ahead, with 2.3 false warnings an hour. XGBoost was only slightly better at it than logistic regression. [Details](docs/connectivity.md).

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

![Overview: the cooling system turns yellow because the forecast expects an alarm within a minute](docs/overview.png)

![Trip planner: six options, the chance of arriving, and a live blizzard warning](docs/trip.png)

## How it works

```mermaid
flowchart LR
  UI[Flutter web app<br/>+ three.js truck and globe] -->|scenario + seed| API[FastAPI on Vercel]
  UI <-->|WebSocket| LIVE[Live fleet] --> SIM
  API --> SIM[Seeded simulator] --> DET[Physics detectors] --> ML[Early-warning models<br/>+ SHAP]
  API --> TRIP[Trip planner] --> EXT[OSRM, Open-Meteo,<br/>charger snapshot]
  API --> COP[Copilot] -->|tools| DET & ML & TRIP & NHTSA
  COP --> GROQ[Groq models]
  API --> MIS[Missions] --> NET[Link manager] & DEL[Delivery protocol]
  MIS --> SAT[SGP4 orbits] --> CEL[CelesTrak]
  subgraph Docker Compose, not on Vercel
    V[Trucks] <-->|MQTT| B[Mosquitto or<br/>AWS IoT Core] <--> I[Ingest worker] --> DB[(SQLite)]
  end
  DEL -. same code .- V & I
```

| Read more | |
|---|---|
| [Engineering decisions](docs/engineering-decisions.md) | What I chose, what it cost, and what I left out |
| [Architecture](docs/architecture.md) | How the parts fit, and what happens when one fails |
| [Connectivity](docs/connectivity.md) | Satellites, link choice, message delivery, recovery, outage prediction |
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

The copilot's AI is optional: copy `.env.example` to `backend/.env` and add a free [Groq](https://console.groq.com) key. Nothing else needs a key.

To run the MQTT side too, with Docker:

```bash
docker compose up --build            # app on :8000, ingest health on :8081
docker compose stop broker           # break it, wait, then start it again
python backend/scripts/compose_check.py   # or let a script do it and check
```

```bash
pytest                                      # engine tests and quality gates
python scripts/benchmark.py                 # reproduce the physics table, takes seconds
pip install -e ".[ml]" && python ml/train.py   # retrain and re-test the models, about a minute
cd ../flutter_app && flutter test           # app tests
cd ../e2e && npm install && npm test        # browser tests, with the server running
```

## Limits

- No real truck, satellite terminal or AWS account was used. The AWS IoT connection follows its documentation but has only been run against Mosquitto.
- Link quality comes from a model with assumed latency, loss and power for each link, not from field measurements.
- Cellular dead zones along a trip are guessed from hills and distance to towns, because no carrier publishes free coverage data.
- Live trucks run at ten times real speed, for one simulated hour. Resuming works by recomputing the simulation, which real trucks would replace with a stored event log.
- The motor, battery and drag values are estimates tuned so that 60 mph matches the published 314-mile range.
- Trips ignore traffic, charger outages and towing. Charging cost assumes one price everywhere.
- The copilot check covers numbers, not wording. The server sends the real alert list with every question and adds any active fault the answer leaves out.
- The free AI quota is about 300 requests a day, and a question takes two or three. When it runs out, answers come straight from the vehicle data and say so.
- OSRM and Open-Meteo are free public services with no uptime promise. When one is down, the app says which.

## Data

[OSRM](https://project-osrm.org) and [OpenStreetMap](https://www.openstreetmap.org/copyright) (routes and map), [Open-Meteo](https://open-meteo.com) (weather, elevation, place search), [US DOE Alternative Fuel Stations](https://afdc.energy.gov/stations) (chargers), [NHTSA](https://www.nhtsa.gov/recalls) (recalls and complaints), [CelesTrak](https://celestrak.org) (satellite orbits), [National Weather Service](https://www.weather.gov/documentation/services-web-api) (alerts), [Caltrans](https://cwwp2.dot.ca.gov) (closures), [Natural Earth](https://www.naturalearthdata.com) (globe outlines). The truck model is my own; it and the globe are drawn with [three.js](https://threejs.org) (MIT). Barlow font under the [SIL Open Font License](flutter_app/assets/fonts/OFL.txt). Code is [MIT](LICENSE).
