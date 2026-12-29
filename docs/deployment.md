# Deployment

The site runs on Vercel's free plan: a static Flutter build and one Python function.

```bash
vercel deploy --prod
```

`vercel.json` runs `build.sh`, which installs Flutter 3.29.2 if needed and builds the web app. `api/index.py` serves the FastAPI app, and the root `requirements.txt` lists only what it needs at run time.

| Setting | Value | Why |
|---|---|---|
| `GROQ_API_KEY` | Secret, optional | Turns on the AI. Without it, the copilot answers from vehicle data |
| `maxDuration` | 300 s | Length of one WebSocket connection before the browser is handed to a new one |
| `Content-Security-Policy` | `frame-ancestors 'none'` | Other sites can't embed the page |

Training libraries (XGBoost, scikit-learn) are never deployed. The trained models are `backend/data/models.json`.

## After a deploy

1. `GET /api/health` shows the new version.
2. Overview plays, and the truck appears in 3D.
3. Live fleet shows "Live". Break a part and wait for the alert.
4. Ask the copilot for a trip and a chart.
5. Download a PDF report.

To run the browser tests against the site: `cd e2e && BASE_URL=https://rivian-vehicle-intelligence.vercel.app npm test`.

To roll back, promote the previous deployment in the Vercel dashboard. Nothing is stored, so there are no migrations to undo.

## Rebuilding the committed files

| File | Command |
|---|---|
| `backend/data/models.json`, `model_report.json` | `python ml/train.py` |
| `flutter_app/web/twin/twin.js` | `cd flutter_app/twin && npm install && npm run build` |
| `flutter_app/test/fixtures` | `python scripts/app_fixtures.py` |
| The charger list | `python scripts/refresh_chargers.py` |
