# Testing

| Suite | What it covers | Runs in CI |
|---|---|---|
| `backend/tests` (142 tests) | Simulator, detectors, models, trips, copilot, API, WebSocket | Yes, fails below 85% coverage. Last measured: 93% |
| Detection gate (`test_benchmark.py`) | Fails below 80% of faults named or above 0.15 false alarms per hour | Yes |
| `flutter_app/test` (31 tests) | Pages at phone, tablet and desktop size, alerts, copilot, live reconnects | Yes |
| `e2e` (11 tests) | The built app in Chrome against the real API: every main page, 3D, PDF, CSV | Yes |
| `evals/copilot_eval.py` (25 questions) | Tool choice, content and invented numbers, with the real AI | By hand, because it uses about a fifth of the free daily quota |

## Checks that keep the halves in step

- **Same model, two runners.** Predictions and SHAP values from the Python tree runner are compared with XGBoost's own.
- **Same API, two languages.** The app's test data is written by the real API. A backend test fails if a response changes and the files are not refreshed.
- **No looking ahead.** Tests check that features at a given second don't change when later readings do.

## Load

`python scripts/load_test.py`, 20 clients for 10 seconds against one local process on an Apple M2, with a new drive each time so the cache can't help:

| Request | Median | 95th percentile |
|---|---|---|
| Simulate and analyze a drive | 572 ms | 1,179 ms |
| Explain a forecast | 448 ms | 742 ms |

That was 51 requests a second with no errors. The work is all processor time, so requests queue behind one another. Alone, a drive takes about 60 ms. Vercel adds instances under load, which this test does not measure.

## Not tested

- Screen readers by hand. Labels, focus order and contrast were designed for them, and the browser tests find text through the accessibility tree.
- Voice input in CI, since it needs a microphone and the browser maker's service.
- Physical phones. Phone layouts are tested at phone size in desktop Chrome.
