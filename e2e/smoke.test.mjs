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
  ['/network', /Every truck, minute by minute/],
  ['/connectivity', /Predicting a lost connection/],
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

/** True once a drawing made outside Flutter is on the page. */
const drawn = (page) => page.waitForFunction(() => {
  const find = (root) => [...root.querySelectorAll('*')].some((n) =>
    (n.tagName === 'CANVAS' && n.getAttribute('role') === 'img' && n.width > 100)
    || (n.shadowRoot && find(n.shadowRoot)));
  return find(document);
}, null, { timeout: 20_000 });

test('the globe draws, in 3D on a desktop and flat on a phone', async () => {
  for (const viewport of [{ width: 1400, height: 1400 }, { width: 390, height: 1400 }]) {
    const { page, problems } = await open('/satellites', viewport);
    await sees(page, /In view is not the same as in service/);
    await drawn(page);
    await sees(page, /in view above 25/);
    assert.deepEqual(problems, []);
    await page.close();
  }
});

test('the engineering demo runs from the overview to its report', async () => {
  const { page, problems } = await open('/overview', { width: 1400, height: 1400 });
  await sees(page, /Vehicle health/);
  await page.getByRole('button', { name: 'Run Engineering Demo' }).first().click();
  await sees(page, /Amazon Leo satellites identified/);
  await drawn(page);
  const skip = page.getByRole('button', { name: 'Skip to the next step' });
  for (let i = 0; i < 11; i++) if (await skip.isEnabled()) await skip.click();
  await sees(page, /Same drive, four ways to choose a link/);
  await sees(page, /722 of 722 messages arrived/);
  assert.deepEqual(problems, []);
  await page.close();
});

test('breaking the network in the lab changes the run', async () => {
  const { page, problems } = await open('/lab', { width: 1400, height: 1400 });
  await sees(page, /Break something now/);
  await page.getByRole('button', { name: 'Message broker disconnected' }).click();
  await sees(page, /Message broker disconnected, 0:02 for 60 s/);
  assert.deepEqual(problems, []);
  await page.close();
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
