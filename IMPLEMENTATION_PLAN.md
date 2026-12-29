# Implementation plan

## Version 6: connected vehicles

**Starting point (audit of 5.0).** A seeded simulator, physics detectors, forecasts, a live WebSocket fleet, trips and a checked copilot. There was no model of the network, no message delivery and nothing long-running. One CI test failed at random, because the server could end a session before the client's message arrived. The plan was to keep all of it and add the network as another pure function of a seed.

| Phase | Status | What was built |
|---|---|---|
| 1. Satellite engine | Done | SGP4 positions, passes, gaps, freshness, fallback. Checked against Skyfield |
| 2. 3D dashboard | Done | Globe with orbits, passes, time control, filters. Flat map on phones |
| 3. Hybrid connectivity | Done | Four links, dead zones, faults, a weighted link manager compared with three simpler ones |
| 4. MQTT and AWS IoT | Done locally | Trucks, ingest worker, shadows, replay. AWS itself not tried |
| 5. Outage prediction | Done | Four methods, calibration, an unseen road. Gains are modest |
| 6. Trips | Done | Six options, connection estimate, weather alerts, closures. No TomTom |
| 7. Copilot | Done | Six tools for satellites, links, what-if, fleet ranking and charts |
| 8. Interface | Done | Grouped menu, satellite color, 3D truck higher on phones |
| 9. Simulation Lab | Done | Twelve faults at any second, seven missions, replay by number |
| 10. Metrics | Done | Browser timing, MQTT load test, simulated results kept apart |
| 11. Testing | Done | See [testing](docs/testing.md) |
| 12. Deployment | Done | Vercel unchanged. Docker Compose for the MQTT side |
| 13. Recruiter demo | Done | One button, twelve steps, about a minute |

## Version 5: the platform

| Phase | What was built |
|---|---|
| 1. Design | New light and dark themes, collapsible sidebar, phone navigation, loading, empty and error states, reduced motion |
| 2. Overview | Health score, 3D truck, clickable readings, alerts, forecasts, recent drives, 11 scenarios including two faults at once |
| 3. 3D truck | Rotate, zoom, select, x-ray, exploded, heat and energy flow views, automatic fault highlighting, 2D fallback |
| 4. Predictive maintenance | Trained and compared four methods at three time ranges, with a results page |
| 5. Explanations | SHAP values, evidence, other causes, observed accuracy, next step |
| 6. Copilot | Seven new tools, plain and engineer styles, suggested questions per page, sources, offline answers |
| 7. Charts from words | Five chart types through a validated format, CSV and image export, alerts marked on shared timelines |
| 8. Trips | Hourly forecast for the time of arrival, leaving time, four options, cost |
| 9. Reliability | Owner complaints by part and month, search, R1T and R1S side by side, recalls |
| 11. History, in part | CSV import and export, recent drives on the device |
| 12. Reports | PDF health report |
| 13. Voice | Ask, open pages and hear answers, starting only when pressed |
| 14. Testing | Browser tests, shared test data, coverage gate, load test |
| 15. Documentation | README and `docs/` |

## Not done, and why

| Item | Reason | What would unblock it |
|---|---|---|
| Smartcar simulator (phase 10) | Can't be tested without a developer account, so it isn't claimed | A free Smartcar developer account |
| PostgreSQL (phase 11) | Nothing needs storing yet. See [data storage](docs/database.md) | Real trucks or user accounts |
| TomTom traffic and charger availability | Needs a key and has a quota | A free TomTom key |
| Word-by-word AI answers | Numbers are checked before anything is shown | Checking sentence by sentence |
| Remaining useful life | No simulated part wears out over months | Real service history |
| AWS IoT Core, for real | Needs an account and can cost money | An AWS account and a certificate per vehicle |

## Worth doing next

1. Try the site on physical phones and with a screen reader.
2. Connect the Vercel project to GitHub, so each pull request gets its own preview.
3. Test the detectors on a public set of real EV battery data.
