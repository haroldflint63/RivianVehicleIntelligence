# Testing

| Suite | What it covers | Runs in CI |
|---|---|---|
| `backend/tests` (227 tests) | Simulator, detectors, models, trips, copilot, API, WebSocket, satellites, delivery, MQTT | Yes, fails below 85% coverage. Last measured: 95% |
| Detection gate (`test_benchmark.py`) | Fails below 80% of faults named or above 0.15 false alarms per hour | Yes |
| `flutter_app/test` (48 tests) | Pages at phone, tablet and desktop size, alerts, copilot, live reconnects | Yes |
| `e2e` (16 tests) | The built app in Chrome against the real API: every main page, the truck, the globe, the whole demo, breaking a link, PDF, CSV | Yes |
| `flutter_app/twin` (3 tests) | Browser orbits against the server's, and that the committed bundle matches its source | Yes |
| `compose_check.py` | Docker Compose with Mosquitto: stop the broker, start it, nothing may be lost | Yes |
| `fleet_load.py` | 12, 50, 100 and 500 trucks over MQTT, one in ten cut off. Fails if a message is lost | Yes |
| `evals/copilot_eval.py` (25 questions) | Tool choice, content and invented numbers, with the real AI | By hand, because it uses about a fifth of the free daily quota |

## Checks that keep the halves in step

- **Same model, two runners.** Predictions and SHAP values from the Python tree runner are compared with XGBoost's own.
- **Same API, two languages.** The app's test data is written by the real API. A backend test fails if a response changes and the files are not refreshed.
- **Two orbit libraries.** Positions and passes are compared with Skyfield, which the app itself never uses.
- **Saved results.** Tests run a fleet and the app's test data again and fail if the committed files are out of date.
- **No looking ahead.** Tests check that features at a given second don't change when later readings do.

## Load

`python scripts/load_test.py`, 20 clients for 10 seconds against one local process on an Apple M2, with a new drive each time so the cache can't help:

| Request | Median | 95th percentile |
|---|---|---|
| Simulate and analyze a drive | 572 ms | 1,179 ms |
| Explain a forecast | 448 ms | 742 ms |

That was 51 requests a second with no errors. The work is all processor time, so requests queue behind one another. Alone, a drive takes about 60 ms. Vercel adds instances under load, which this test does not measure.

The MQTT results are in the [README](../README.md#does-it-work).

## Not tested

- AWS IoT Core. The client has only met Mosquitto and a Python broker.
- Real radios. Every link is a model.

- Screen readers by hand. Labels, focus order and contrast were designed for them, and the browser tests find text through the accessibility tree.
- Voice input in CI, since it needs a microphone and the browser maker's service.
- Physical phones. Phone layouts are tested at phone size in desktop Chrome.
