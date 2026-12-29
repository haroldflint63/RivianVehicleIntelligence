// Opens the built app in a real browser against the real API. Needs Chrome and a running server:
//   cd backend && python scripts/serve.py      then      cd e2e && npm install && npm test
import assert from 'node:assert/strict';
import { after, before, test } from 'node:test';
import { chromium } from 'playwright-core';

const BASE = process.env.BASE_URL ?? 'http://localhost:8000';
let browser;
before(async () => { browser = await chromium.launch({ channel: 'chrome' }); });
after(() => browser?.close());

/** Opens a page and fails on any browser error. */
async function open(path, viewport = { width: 1400, height: 900 }) {
  const page = await browser.newPage({ viewport });
  const problems = [];
  page.on('pageerror', (e) => problems.push(String(e)));
  page.on('console', (m) => m.type() === 'error' && problems.push(m.text()));
  await page.goto(`${BASE}/#${path}`);
  return { page, problems };
}
/** Flutter draws on a canvas, so text is found through the accessibility tree it publishes. */
const sees = (page, text) =>
  page.getByText(text).or(page.getByLabel(text)).first().waitFor({ timeout: 20_000 });

for (const [path, text] of [
  ['/overview', /Vehicle health/],
  ['/live', /need attention|healthy/],
  ['/drive', /Live drive/],
  ['/diagnostics', /How close is each check/],
  ['/maintenance', /What drives this forecast/],
  ['/trip', /Plan trip/],
  ['/analytics', /Temperatures/],
  ['/models', /Faults correctly named/],
  ['/settings', /Where the data comes from/],
]) {
  test(`${path} loads without errors`, async () => {
    const { page, problems } = await open(path);
    await sees(page, text);
    assert.deepEqual(problems, []);
    await page.close();
  });
}

test('the 3D truck draws, and the phone layout has it too', async () => {
  for (const viewport of [{ width: 1400, height: 900 }, { width: 390, height: 844 }]) {
    const { page, problems } = await open('/diagnostics', viewport);
    await sees(page, /How close is each check|Alerts on this drive/);
    await page.waitForFunction(() => {
      const find = (root) => [...root.querySelectorAll('*')].some((n) =>
        (n.tagName === 'CANVAS' && n.style.touchAction === 'pan-y' && n.width > 100)
        || (n.shadowRoot && find(n.shadowRoot)));
      return find(document);
    }, null, { timeout: 15_000 });
    assert.deepEqual(problems, []);
    await page.close();
  }
});

test('the PDF report and CSV export download', async () => {
  const page = await browser.newPage();
  const pdf = await page.request.get(`${BASE}/api/drives/cooling_failure/51/report.pdf?t=500`);
  assert.equal(pdf.status(), 200);
  assert.equal((await pdf.body()).subarray(0, 5).toString(), '%PDF-');
  const csv = await page.request.get(`${BASE}/api/drives/cooling_failure/51/telemetry.csv`);
  const back = await page.request.post(`${BASE}/api/telemetry`, {
    headers: { 'Content-Type': 'text/csv' }, data: await csv.body(),
  });
  assert.equal(back.status(), 200);
  assert.ok((await back.json()).events.some((e) => e.fault === 'motor_cooling'));
  await page.close();
});
