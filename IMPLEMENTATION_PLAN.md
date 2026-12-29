# Implementation plan

Status of the platform upgrade. The starting point was a live fleet, one replayed drive, a trip planner, a recall list and a copilot.

## Done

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
| Docker | Not installed on the development machine, so it couldn't be tested | |

## Worth doing next

1. Try the site on physical phones and with a screen reader.
2. Connect the Vercel project to GitHub, so each pull request gets its own preview.
3. Test the detectors on a public set of real EV battery data.
