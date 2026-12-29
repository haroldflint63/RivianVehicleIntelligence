# Architecture

One FastAPI app and one Flutter web app, deployed together on Vercel. There is no database and no always-on server.

```mermaid
flowchart TB
  subgraph Browser
    UI[Flutter pages] --- TWIN[three.js truck]
    UI --- STORE[(localStorage:<br/>theme, recent drives)]
  end
  subgraph Vercel function
    SIM[simulator.py] --> DRIVE[drive.py] --> DET[detectors.py]
    DET --> FEAT[features.py] --> TREES[trees.py] --> INS[insights.py]
    COP[copilot.py]
    TRIP[trip.py] --> PROV[providers.py]
  end
  UI -->|HTTP| DRIVE & INS & TRIP & COP
  UI <-->|WebSocket| LIVE[live.py] --> SIM
  COP --> INS & DET & TRIP
  COP --> GROQ[Groq]
  PROV --> OSRM & OM[Open-Meteo] & NHTSA
```

## One drive, start to finish

1. The browser asks for a scenario and a seed, such as `cooling_failure` and `51`.
2. The simulator builds 12 minutes of sensor readings. The same pair always gives the same drive.
3. The detectors read it second by second. They never see what was broken.
4. The features and models run over the same seconds, using past readings only.
5. The whole result, about 65 KB, goes to the browser. Play, pause and scrub then need no connection.

## Who may do what

| Part | May raise an alert | May explain | May see the true fault |
|---|---|---|---|
| Physics detectors | Yes | | No |
| Early-warning models | No, only a labelled forecast | Yes, through SHAP | No |
| Copilot | No | Yes, from tool results | No |
| Grading (benchmark, training labels) | | | Yes |

## When something fails

| Failure | What the user gets |
|---|---|
| All AI models are busy or down | The active alert and readings, labelled as not from AI |
| The routing or weather service is down | A message naming the service. Everything else works |
| The live connection drops | It resumes from the same second, on any server. See the [protocol](live-protocol.md) |
| No WebGL | A 2D drawing with the same parts and statuses |
| No speech recognition | The microphone button is hidden |
| A bad CSV file | A message naming the line or column |

## Security

- The AI key exists only on the server.
- The browser sends a seed, not sensor values, so it can't feed the copilot invented data.
- Copilot tools take typed arguments from fixed lists. It can't run code, SQL or free-form chart definitions.
- Text from tools is marked as data, so an instruction hidden in an owner complaint is not a command.
- Uploads are limited to 1 MB, parsed as numbers and never stored.
- Costly endpoints are rate limited per address. The limit is per server instance, so it slows abuse but isn't a hard cap.
