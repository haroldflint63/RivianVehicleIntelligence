# Connectivity

How a truck stays in touch, what is real, and how recovery works.

| Real or calculated | Simulated |
|---|---|
| Satellite orbits (CelesTrak), positions, passes and gaps | Signal strength, latency, loss, bandwidth and power of every link |
| MQTT, the broker outage and the load test in CI | Trucks, dead zones, faults, and outages in missions |
| Weather alerts and California road closures | Coverage along a planned trip, guessed from hills and distance to towns |

## Satellites

[`satellites.py`](../backend/vehicle_intel/satellites.py) reads public orbits for Amazon Leo and moves them with SGP4. From that it finds what is above a place, when each satellite rises and sets, and when none is up. Orbits are fetched at most once every two hours and fall back to a saved copy. The app always shows their age.

**A satellite in view is not service.** Amazon publishes no coverage or terminal data to use, so the app calls this *geometric visibility*. In missions, a satellite link needs one in view, a clear sky and a working terminal. The rest of that link is assumed.

## Choosing a link

[`network.py`](../backend/vehicle_intel/network.py) scores every link each second from the noisy readings a modem would report. It never sees the simulator's hidden state.

| Part of the score | Weight |
|---|---|
| Reliability: packet loss, and the forecast chance of an outage | 0.35 |
| Latency | 0.25 |
| Bandwidth | 0.15 |
| Signal quality | 0.15 |
| Power | 0.10 |

Another link must score 0.06 higher for 5 seconds, and the current one must have been used for at least 12. A dead link is left at once. The Simulation Lab lets you change the weights.

Assumed typical values:

| Link | Latency | Loss | Bandwidth | Power | Time to connect |
|---|---|---|---|---|---|
| 5G | 28 ms | 0.2% | 180 Mbps | 3.5 W | 1 s |
| LTE | 55 ms | 0.4% | 35 Mbps | 2.5 W | 1 s |
| Wi-Fi | 14 ms | 0.2% | 120 Mbps | 1.2 W | 2 s |
| Satellite | 22 ms | 0.6% | 80 Mbps | 75 W, 25 W on standby | 14 s, or 1 s when ready |

Those 14 seconds are why prediction can help: a forecast outage starts the terminal early.

### Results

280 simulated drives, seven roads with 40 runs each:

| | Offline | Never offline | Switches | Power |
|---|---|---|---|---|
| Cellular only | 275 s | 0 | 0.4 | 1.8 W |
| Satellite, after cellular dies | 90.8 s | 0 | 0.8 | 44 W |
| Score every link | 81.8 s | 51 | 1.7 | 38 W |
| Score and predict | 81.1 s | 73 | 1.4 | 43 W |

Prediction adds little on average: it helped 83 drives and hurt 48. Its real gain is 22 more drives with no interruption at all.

## Delivering messages

[`delivery.py`](../backend/vehicle_intel/delivery.py) is used by both the simulator and the MQTT workers.

- Each message gets a number and stays on the truck until the server confirms it is **saved**, not just received.
- Critical alerts go first, then the oldest messages.
- Unconfirmed messages are sent again, waiting longer each time. Reconnecting waits are random, so a fleet doesn't return all at once.
- The server drops repeats, using vehicle, boot and message number. Sending at least once and saving once gives one copy of each.
- Storage holds 2,000 messages. When full, the oldest of the least important is dropped, counted, and reported as lost.

### What happens when something breaks

| Failure | Response | Checked by |
|---|---|---|
| Cellular drops | Switch to satellite, or store messages | Mission tests |
| Every link drops | Store, then alerts first on return | Mission tests, the demo |
| The broker stops | Trucks and worker reconnect with growing waits, then catch up | CI, with a real Mosquitto |
| A truck disconnects during load | It resends what was not confirmed | CI load test |
| A confirmation is lost | The message is sent again and the repeat is dropped | Unit tests |
| The worker restarts | It remembers what it saved, so repeats are still dropped | MQTT tests |
| The truck restarts | Numbering starts again under a new boot number. **Messages not yet sent are lost**, because the simulated truck keeps them in memory | Not tested |

In the CI check the broker was down for about 12 seconds. The worker had caught up 8 seconds after it returned, with nothing missing. Trucks that were cut off in the load test show it: across all trucks P99 was 2 to 3 seconds, the length of the cut.

## Predicting outages

The model gives the chance of losing cellular within 60 seconds. It uses nine readings from the last minute: signal, its trend and variation, packet loss, latency and the other cellular network's signal. It was trained on 780 simulated drives, its percentages were corrected on 270 more, and it was tested on 480 it had never seen.

Each method is allowed about 2 false warnings an hour:

| | Average precision | Outages announced | Typical head start | False warnings per hour |
|---|---|---|---|---|
| Signal is weak | 0.389 | 481 of 488 | 9 s | 1.90 |
| Straight-line trend | 0.360 | 454 of 488 | 14 s | 1.36 |
| Logistic regression | 0.502 | 484 of 488 | 15 s | 1.53 |
| XGBoost | **0.512** | 478 of 488 | **19 s** | 1.63 |

The app warns at 50%, a slightly lower bar: 482 of 488 outages, 20 seconds ahead, 2.28 false warnings an hour.

- **XGBoost barely beats logistic regression.** It is used for the longer head start.
- **A warning usually comes late in the 60 seconds.** Only 29% of the moments before an outage are flagged, though nearly every outage is flagged at some point.
- **Percentages are wrong on unfamiliar roads.** On a canyon road left out of training, it still announced 529 of 541 outages, but its percentages no longer matched what happened (Brier score 0.23, against 0.06).

## Limits

- Results come from a simulator I wrote. They say how well this works there, not on a real network.
- Nothing has run on a real truck, modem, satellite terminal or AWS account.

## Reproduce

```bash
cd backend
python ml/train_outage.py             # the model and its report
python scripts/network_benchmark.py   # the four ways of choosing a link
python scripts/compose_check.py       # the broker outage, with Docker Compose running
```
