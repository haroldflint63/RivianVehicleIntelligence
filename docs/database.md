# Data storage

There is no database. This page says where each kind of data lives instead, and when that would have to change.

| Data | Where it lives | Why that is enough |
|---|---|---|
| Drives | Nowhere. Rebuilt from a scenario and a seed | Rebuilding takes about 60 ms, and recent ones are cached |
| Live fleet sessions | In the browser, sent back on reconnect | See the [protocol](live-protocol.md) |
| Theme, answer style, recent drives | `localStorage` | One person, one device, no account |
| Uploaded CSV files | Memory, for one request | Not keeping driving data is the simplest way to protect it |
| Chargers, trained models, test results | JSON files in the repository | They change with a commit, so every version can be traced |
| Charts and drives to keep | CSV and image downloads | The user owns the file |

## When a database would be needed

- **Real trucks.** Their readings can't be recomputed, so they need an append-only event log.
- **Accounts**, or drives shared between devices.
- **Trends over months**, such as battery wear.

The app reads a drive through one function, `run_drive(scenario, seed)`, so a stored drive could be loaded in the same place.
