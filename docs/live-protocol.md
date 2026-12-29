# Live stream protocol

`wss://<host>/api/live`, JSON text messages, version 1. The server is [`live.py`](../backend/vehicle_intel/live.py) and the browser side is [`live_controller.dart`](../flutter_app/lib/live_controller.dart).

## The problem

Serverless functions suit a free demo, but they cut every connection after a few minutes, and the next one may land on a different machine. The usual fix is a database or Redis holding each session.

This project doesn't need one. A truck's state depends only on its seed, the faults the viewer added, and the time. The browser keeps the last two and sends them when it reconnects. Any server can then rebuild the fleet and continue from the next frame.

```mermaid
sequenceDiagram
  participant B as Browser
  participant S1 as Server A
  participant S2 as Server B
  B->>S1: start
  S1->>B: hello (trucks, history)
  S1->>B: frame t=245, 250, 255...
  B->>S1: inject truck 0, tire_leak
  S1->>B: injected at t=256
  S1--xB: connection lost after t=300
  B->>S2: start, resume_from 300, injections [truck 0, tire_leak, 256]
  S2->>B: hello (resumed)
  S2->>B: frame t=305
```

A test compares an interrupted session with an uninterrupted one: the frames are identical.

## Browser to server

| Message | Fields | Notes |
|---|---|---|
| `start` | `v`, optional `resume_from`, `injections` | Must arrive first, within 10 seconds |
| `inject` | `truck`, `fault` | One fault per truck: `motor_cooling`, `motor_temp_sensor`, `tire_leak` or `pack_resistance` |
| `ping` | `id` | Measures round-trip time |

## Server to browser

| Message | Meaning |
|---|---|
| `hello` | Session accepted. Includes the trucks and, for a new session, the first four minutes of history |
| `frame` | Readings for all trucks, plus any new alerts. Two per second, each covering five simulated seconds |
| `injected` | The fault was added, and when. The browser stores this so it can resume |
| `rejected` | The fault was refused, with a reason |
| `pong` | Reply to `ping` |
| `handover` | The server is about to close a healthy connection. Reconnect now |
| `end` | The simulated hour is over |

## Rules

- **Handover:** the server ends each connection after four minutes, before the platform's five-minute cut.
- **Retry:** after an unexpected drop the browser waits about 0.5, 1, 2, 4 and 8 seconds, randomised so that clients don't all return together. Then it stops and shows a button.
- **Duplicates:** the browser ignores any frame that isn't newer than its last one.
- **Idle:** it disconnects when the tab is hidden or another page is open, and resumes on return.
- **Limits:** 40 connections per server instance, 20 new connections a minute per address, 4,000 characters per message, same origin only.
- **Close codes:** `1000` finished, `1008` bad message, `1012` handover, `1013` full.

## The cost

Resuming replays the trucks from the start, so the work grows with session length. That is why a session is capped at one simulated hour. The slowest catch-up I measured was 0.45 seconds on a laptop. Real trucks can't be recomputed from a seed, so a production system would need a stored event log instead.
