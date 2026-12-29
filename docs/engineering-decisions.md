# Engineering decisions

## Choices and what they cost

**A drive is a pure function of a scenario and a seed.** The first version streamed from an always-on server. The free host suspended it and the demo died. Now any server can rebuild any drive, and any bug can be replayed. The cost is recomputing about 50 ms of work per drive.

**Live sessions are kept in the browser.** Serverless cuts connections every few minutes. The browser sends back its last timestamp and the faults it added, and any server continues from there. Real trucks would need a stored event log instead.

**Physics raises alarms, and machine learning only forecasts them.** An alarm should be testable, explainable and independent of training data. The models predict *whether a physics alarm is coming*, so a bad model can cost an early warning but never a real one.

**The models run without a machine learning library.** XGBoost and its dependencies would make the serverless function much larger and slower to start. Training exports the trees to JSON, and about 120 lines of Python run them and compute exact SHAP values. Tests compare the results with XGBoost's own.

**Warn at 50%.** Tuned thresholds came out near 0% for cooling, which scored well but meant nothing to a driver. "More likely than not" gives up some lead time and is easy to explain. It was measured separately, not assumed.

**Answers appear only after their numbers are checked.** Streaming the text word by word would look faster, but it would show wrong numbers before the check could catch them.

**The 3D truck is drawn on demand.** It redraws when something moves and stops when hidden or paused, which saves battery on a phone. The model is original geometry, so there are no licensing questions.

**Charge stops are chosen by dynamic programming.** This finds the fastest set of stops that keeps the reserve even on a bad day (90th percentile energy use).

**The charger list is a committed snapshot.** No key and no rate limit, but new chargers need a [refresh](../backend/scripts/refresh_chargers.py).

**Confirm after the database commit, not after MQTT.** MQTT's own confirmation only says the broker has the message. If the worker crashed next, the message would be gone. Trucks keep each message until the worker says it is saved. The cost is an extra message each way.

**One delivery protocol, two places.** The simulator and the MQTT clients run the same code, so the demo shows the behaviour that the Docker tests check.

**Satellite positions are worked out twice.** The server uses SGP4 for passes and missions, and the browser uses its own copy so time can be scrubbed without requests. Shared test data keeps them within 0.1 km.

**Missions use saved orbits and a fixed date.** Live orbits would make yesterday's replay different today.

**A link must be clearly better for 5 seconds before a switch.** Without this, a truck at the edge of coverage switched back and forth. The cost is staying a little longer on a fading link.

## Left out on purpose

| Idea | Why not |
|---|---|
| PostgreSQL | Nothing needs storing. Drives are recomputed, and preferences stay in the browser. See [data storage](database.md) |
| Smartcar connection | It needs a developer account and an owner's consent. I can't test it, so I don't claim it. CSV import covers outside data |
| TomTom traffic and charger availability | It needs a key and has a quota. Trips say they ignore traffic |
| A coverage map for Amazon Leo | None is published. The app shows where satellites are and says that is not service |
| Real AWS resources | They can cost money and need an account. Mosquitto accepts the same topics |
| Remaining useful life | No simulated part wears out over months, so any number would be invented |
| Tuning models on the test drives | It would make the scores look better and mean less |

## Mistakes worth keeping

- **"154 warnings per hour."** The copilot turned "154 of 160 alarms" into a rate. The number check passed, because 154 was real. The tool now returns finished sentences instead of bare numbers.
- **The chart that wasn't there.** One prompt line made a smaller model describe charts it had never drawn. The instruction now arrives only with a real chart, and code removes such sentences.
- **The terminal that switched itself off.** With cellular gone, the forecast said "cellular is steady" and shut the satellite terminal down. There is now no forecast without a signal.
- **The lines that never appeared.** three.js can't lengthen an existing line, so satellite links were cut off without an error. Only a screenshot showed it.
- **A crash reported as bad input.** Sorting chargers failed when two were equally far away, and a broad error handler called it an invalid argument. It is fixed, tested, and now logged.
- **Healthy, with an alarm coming.** The Overview said every system matched while the forecast was at 95%. It now shows the early warning.
