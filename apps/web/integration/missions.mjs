// Run only via device_chain.py. stdin is independent HTTPS evidence, not page input.
import assert from 'node:assert/strict';
import { createHash, X509Certificate } from 'node:crypto';
import { readFileSync } from 'node:fs';
import chrome from '@sparticuz/chromium';
import { chromium } from 'playwright-core';

const [, , port, cert] = process.argv;
assert.match(port, /^\d{4,5}$/);
const origin = `https://localhost:${port}`;
const { index, track, other } = JSON.parse(readFileSync(0, 'utf8'));
const key = new X509Certificate(readFileSync(cert)).publicKey;
const pin = createHash('sha256').update(key.export({ type: 'spki', format: 'der' })).digest('base64');
const browser = await chromium.launch({ executablePath: await chrome.executablePath(), args: [
  '--no-proxy-server', '--host-resolver-rules=MAP localhost 127.0.0.1, MAP * ~NOTFOUND',
  `--ignore-certificate-errors-spki-list=${pin}`,
] });
let step = 'dashboard HTTP 200';
try {
  const page = await browser.newPage({ serviceWorkers: 'block' });
  page.setDefaultTimeout(15000);
  const unexpected = [];
  page.on('pageerror', () => unexpected.push('script error'));
  page.on('request', request => {
    const url = new URL(request.url());
    if (url.origin !== origin || url.pathname === '/universe.json') unexpected.push('external or fixture request');
  });
  const button = name => page.getByRole('button', { name, exact: true });
  const dialog = page.getByRole('dialog');
  const map = page.locator('main svg[role="img"]');
  const rows = page.getByRole('button', { name: /^Mission \d+ ·/ });
  async function login(email) {
    await button('Sign in').click();
    await dialog.getByLabel('Email').fill(email);
    await dialog.getByLabel('Password', { exact: true }).fill('synthetic-only');
    const [response] = await Promise.all([
      page.waitForResponse(origin + '/v1/auth/login'),
      dialog.getByRole('button', { name: 'Sign in', exact: true }).click(),
    ]);
    assert.equal(response.status(), 204);
  }
  async function read(suffix, expected) {
    const response = await page.waitForResponse(origin + '/v1/missions' + suffix);
    assert.equal(response.status(), 200);
    assert.equal(response.headers()['cache-control'], 'no-store');
    assert.equal(response.request().headers()['x-jetpack-account'].toUpperCase(), expected.accountId);
    assert.deepEqual(await response.json(), expected);
  }
  assert.equal((await page.goto(origin)).status(), 200);
  for (const action of ['login', 'reload']) {
    step = `owner ${action}: authenticated index and detail`;
    await Promise.all([
      read('', index), read('/' + track.id.toLowerCase(), track),
      action === 'login' ? login('alice@example.test') : page.reload(),
    ]);
    step = `owner ${action}: paused Mission list and map`;
    await rows.waitFor();
    assert.match(await rows.innerText(), /2023-11-14 22:13:20 UTC\s+1:31 · 7 fixes/);
    await page.getByRole('img', { name: 'All Mission routes' }).waitFor();
    await rows.click();
    assert.equal(await map.getAttribute('aria-label'), await rows.getAttribute('aria-label'));
    for (const [layer, label] of [['Sparks', '1 Spark visited'], ['Sectors', '1 Sector visited']]) {
      await button(layer).click();
      await page.getByText(label, { exact: true }).waitFor();
      await map.locator('polygon.visited').waitFor();
      const lines = await map.locator('polyline').evaluateAll(nodes =>
        nodes.map(node => Array.from(node.points, p => [p.x, p.y])));
      assert.deepEqual(lines.map(line => line.length), [5, 2]);
      // This tiny equatorial recording projects linearly to subpixel accuracy.
      // Compare all fixes in one coordinate frame, including the gap at Pause.
      const fixes = track.segments.flat();
      const [[x, y]] = lines[0];
      const [[lon, lat]] = fixes;
      const scale = (lines[1][0][0] - x) / (track.segments[1][0][0] - lon);
      assert.ok(scale > 0);
      lines.flat().forEach(([px, py], i) => {
        assert.ok(Math.abs(px - x - scale * (fixes[i][0] - lon)) < 0.001);
        assert.ok(Math.abs(py - y + scale * (fixes[i][1] - lat)) < 0.001);
      });
    }
    console.log('PASS Chromium', step, '(5 + 2 fixes, Sparks and Sectors)');
  }
  step = 'same browser logout and second account empty index, list and map';
  await button('Log out').click();
  await Promise.all([
    read('', { accountId: other.toUpperCase(), missions: [] }), login('bob@example.test'),
  ]);
  await page.getByText('No saved Missions yet.').waitFor();
  assert.equal(await rows.count(), 0);
  assert.equal(await map.count(), 0);
  assert.deepEqual(unexpected, []);
  console.log('PASS Chromium', step, 'without fixture requests');
} catch (error) {
  console.error('FAIL Chromium', step, error.name);
  process.exitCode = 1;
} finally {
  await browser.close();
}