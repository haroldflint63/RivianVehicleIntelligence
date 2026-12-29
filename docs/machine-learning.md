# Machine learning

## What is predicted

The chance that a **physics alarm will fire within the next 30, 60 or 120 seconds**, for motor cooling, tires and the battery. Also the motor's temperature over the same times, and average power over the next two minutes.

The models never raise or silence an alarm. If they were wrong every time, the alarms would work exactly as before.

A separate model predicts losing cellular. It is described in [connectivity](connectivity.md#predicting-outages).

## Data

Everything is simulated. No real vehicle data is used anywhere.

| Split | Drives | Used for |
|---|---|---|
| Training | 1,760 | Fitting the models |
| Calibration | 880 | Choosing thresholds and correcting percentages |
| Test | 1,100 | Scored once, reported below |

Each drive is 12 minutes in a different simulated truck: drag, cooling, battery resistance, sensor noise and fault severity all vary.

**Against leakage:** whole drives are split, never rows, so no truck is in two splits. The 17 inputs come from [`features.py`](../backend/vehicle_intel/features.py), which training and the live app share, and which sees only past sensor readings. The true fault is used for grading, never as an input.

## Results

Average precision (PR-AUC) on the test drives. Alarms are rare, about 1 to 5% of moments, so accuracy would look excellent for a model that never warns.

| System, time ahead | Straight-line trend | Isolation forest | Logistic regression | XGBoost |
|---|---|---|---|---|
| Cooling, 30 s | 0.995 | 0.623 | **0.996** | 0.991 |
| Cooling, 60 s | 0.988 | 0.756 | 0.997 | **0.997** |
| Cooling, 120 s | 0.960 | 0.858 | **0.992** | 0.991 |
| Tires, 30 s | 0.922 | 0.171 | 0.920 | **0.928** |
| Tires, 60 s | 0.836 | 0.308 | 0.832 | **0.868** |
| Tires, 120 s | 0.663 | 0.241 | 0.718 | **0.755** |
| Battery, 30 s | 0.723 | 0.013 | 0.778 | **0.782** |
| Battery, 60 s | 0.554 | 0.012 | 0.602 | **0.640** |
| Battery, 120 s | 0.440 | 0.020 | 0.518 | **0.581** |

- **XGBoost wins where prediction is hard**, on batteries and at longer times ahead.
- **Cooling barely needs it.** The gap to expected temperature grows steadily, so a straight line does the job.
- **The isolation forest fails.** It finds unusual moments, and a hard climb is unusual without being a fault.

**In the app**, a warning appears at 50%, 60 seconds ahead:

| System | Warned before the alarm | Typical head start | False warnings per hour |
|---|---|---|---|
| Cooling | 154 of 160 | 58 s | 0.032 |
| Tires | 189 of 189 | 38 s | 0 |
| Battery | 81 of 81 | 22 s | 0.027 |

**Motor temperature** forecasts miss by 1.33, 1.90 and 2.94 °F on average at 30, 60 and 120 seconds. Assuming no change misses by 1.80, 2.81 and 4.84 °F.

The Model performance page has every score, the confusion tables, and a check of whether the percentages can be trusted. Battery forecasts between about 60% and 80% run too high: alarms followed 43% to 69% of the time.

## Explanations

Each forecast comes with SHAP values: how far each reading moved it from a typical moment. They are computed exactly, not sampled, by [`trees.py`](../backend/vehicle_intel/trees.py), and checked against XGBoost's own during training and in tests.

The app also shows how often similar test forecasts came true, what else could cause the pattern, and what to do next. Those last two are written by hand for each system, not generated.

## Limits

- The simulator, detectors and training data share the same equations. Results on real trucks would be worse, by an unknown amount.
- There are only four kinds of fault, and each keeps getting worse at a steady rate.
- Seconds of warning matter less than days. Predicting wear over months would need real service history.

## Reproduce

```bash
cd backend && pip install -e ".[ml]" && python ml/train.py
```

About a minute on a laptop. It rewrites the models, the report and the test data, and stops if the exported trees disagree with XGBoost.
