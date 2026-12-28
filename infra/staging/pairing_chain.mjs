// Started by pairing_chain.py. Only the synthetic device uses a non-browser client.
import assert from 'node:assert/strict';
import { createHash, generateKeyPairSync, randomBytes, sign, X509Certificate } from 'node:crypto';
import { readFileSync, writeFileSync } from 'node:fs';
import { request } from 'node:https';
import { createRequire } from 'node:module';

const [, , web, port, cert, negative] = process.argv;
const owner = readFileSync(0, 'utf8');
const require = createRequire(`${web}/package.json`);
const { chromium } = require('playwright-core');
const chrome = (await import(require.resolve('@sparticuz/chromium'))).default;
const ca = readFileSync(cert);
const digest = data => createHash('sha256').update(data).digest('base64');
const pin = digest(new X509Certificate(ca).publicKey.export({ type: 'spki', format: 'der' }));
const origin = `https://localhost:${port}`;
let step = 'startup';
function check(label) { step = label; }
function pass() { console.log('PASS', step); }

async function device(path, payload, authorization, expected = 200) {
  const headers = { 'Content-Type': 'application/json' };
  if (authorization) headers.Authorization = authorization;
  const reply = await new Promise((resolve, reject) => {
    const req = request({ hostname: '127.0.0.1', servername: 'localhost', ca, port,
      method: 'POST', path: `/v1/pairings${path}`, headers, agent: false }, resolve);
    req.on('error', reject);
    req.setTimeout(10000, () => req.destroy(new Error('timeout')));
    req.end(JSON.stringify(payload));
  });
  const chunks = [];
  for await (const chunk of reply) chunks.push(chunk);
  console.log('device', path || '/create', reply.statusCode);
  assert.equal(reply.statusCode, expected);
  if (expected === 429) assert.ok(Number(reply.headers['retry-after']) > 0);
  return JSON.parse(Buffer.concat(chunks));
}

let browser;
try {
  check('anonymous device invitation');
  const { privateKey, publicKey } = generateKeyPairSync('ed25519');
  const raw = Buffer.from(publicKey.export({ format: 'jwk' }).x, 'base64url');
  const fingerprint = digest(raw);
  const labels = { name: 'Synthetic chain', model: 'Lite' };
  const invite = await device('', { ...labels, publicKey: raw.toString('base64') }, null, 201);
  assert.equal(invite.fingerprint, fingerprint);
  assert.match(invite.code, /^\d{8}$/);
  const ref = { id: invite.id };
  const auth = `Pairing ${invite.deviceSecret}`;
  pass();

  check('Chromium HTTPS login');
  browser = await chromium.launch({ executablePath: await chrome.executablePath(), args: [
    '--no-proxy-server', '--host-resolver-rules=MAP localhost 127.0.0.1, MAP * ~NOTFOUND',
    `--ignore-certificate-errors-spki-list=${pin}`,
  ] });
  const page = await browser.newPage({ serviceWorkers: 'block' });
  page.setDefaultTimeout(15000);
  await page.route(url => url.origin !== origin, route => route.abort());
  page.on('response', r => {
    const path = new URL(r.url()).pathname;
    if (/^\/v1\/[a-z/]+$/.test(path)) console.log('UI', path, r.status());
  });
  const button = name => page.getByRole('button', { name, exact: true });
  const dialog = page.getByRole('dialog');
  const list = page.getByRole('region', { name: 'Account devices' });
  async function submit(name, path, status = 200) {
    const [response] = await Promise.all([
      page.waitForResponse(origin + '/v1/' + path), button(name).click(),
    ]);
    assert.equal(response.status(), status);
    if (response.request().method() === 'POST')
      assert.equal(await response.request().headerValue('origin'), origin);
    if (status !== 204) return response.json();
  }
  await page.goto(origin);
  await button('Sign in').click();
  await dialog.getByLabel('Email').fill('alice@example.test');
  await dialog.getByLabel('Password', { exact: true }).fill('synthetic-only'); // smoke.py fixture
  const identity = page.waitForResponse(r => r.url() === origin + '/v1/me' && r.status() === 200);
  await submit('Sign in', 'auth/login', 204);
  assert.equal((await (await identity).json()).id.toLowerCase(), owner);
  await button('Devices').click();
  await list.getByText('No paired devices.').waitFor();
  pass();
  if (negative === 'timeout') {
    writeFileSync('stall', 'ready');
    Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 30000);
  }

  check('UI lookup and full fingerprint');
  await button('Pair device').click();
  await dialog.getByLabel('Pairing code').fill(invite.code);
  const found = await submit('Check code', 'pairings/lookup');
  assert.equal(found.id, invite.id);
  await dialog.getByText(fingerprint, { exact: true }).waitFor();
  await dialog.getByText(labels.name, { exact: true }).waitFor();
  pass();

  check('UI approval and device comparison');
  const approved = await submit('Approve device', 'pairings/approve');
  const challenge = await device('/status', ref, auth);
  assert.equal(challenge.audience, origin);
  assert.equal(challenge.state, 'approved');
  assert.match(challenge.comparison, /^\d{6}$/);
  assert.equal(challenge.comparison, approved.comparison);
  await dialog.getByText(challenge.comparison, { exact: true }).waitFor();
  assert.equal(await button('Finish pairing').count(), 0);
  pass();

  check('synthetic Ed25519 device confirmation and browser poll');
  const expiry = Buffer.alloc(8);
  expiry.writeBigUInt64BE(BigInt(invite.expiresAt));
  const message = Buffer.concat([Buffer.from(`jetpack:p4:physical-accept:v1\0${origin}\0`),
    ...[invite.id, challenge.approvalId, fingerprint, challenge.nonce].map(x => Buffer.from(x, 'base64')),
    Buffer.from(challenge.comparison), expiry]);
  const signature = sign(null, message, privateKey).toString('base64');
  // Subscribe before confirmation so even a fast authenticated poll is observed.
  const [poll, confirmation] = await Promise.all([
    page.waitForResponse(async response => response.url() === origin + '/v1/pairings/status' &&
      response.status() === 200 && (await response.json()).state === 'confirmed'),
    device('/confirm', { ...ref, signature }, auth),
  ]);
  assert.deepEqual(confirmation, { state: 'confirmed' });
  assert.equal(poll.request().method(), 'POST');
  assert.equal(await poll.request().headerValue('origin'), origin);
  assert.equal((await poll.request().headerValue('x-jetpack-account')).toLowerCase(), owner);
  assert.deepEqual(poll.request().postDataJSON(), ref);
  const status = await poll.json();
  assert.equal(status.state, negative === 'poll' ? 'pending' : 'confirmed');
  assert.equal(status.expiresAt, invite.expiresAt);
  await button('Finish pairing').waitFor();
  pass();

  check('UI enrollment and refreshed owner inventory');
  const receipt = await submit('Finish pairing', 'devices/pair', 201);
  assert.equal(receipt.fingerprint, fingerprint);
  await dialog.getByText('Enrollment verified. Sync has not started.').waitFor();
  await button('Close').click();
  await list.getByText(fingerprint, { exact: true }).waitFor();
  const inventory = await submit('Refresh devices', 'devices');
  assert.deepEqual(inventory.devices, [{ ...labels, ...receipt }]);
  writeFileSync('binding.json', JSON.stringify({
    fingerprint: Buffer.from(fingerprint, 'base64').toString('hex'),
    invitation: Buffer.from(invite.id, 'base64').toString('hex'),
  }), { mode: 0o600 });
  await list.getByText(labels.name, { exact: true }).waitFor();
  await list.getByText(fingerprint, { exact: true }).waitFor();
  pass();

  // Both 429s are API decisions via nginx, not nginx's own burst limiter.
  // The malformed header takes nginx's internal debit path; the well-formed
  // but incorrect secret reaches the API status handler directly via proxy.
  check('shared API budget via nginx: five mixed 401s then status and internal debit 429');
  const malformed = 'Bearer synthetic';
  const wrong = `Pairing ${randomBytes(32).toString('base64')}`;
  for (const [credential, status] of [[malformed,401], [wrong,401], [malformed,401],
    [wrong,401], [malformed,401], [wrong,429], [malformed,429]]) {
    const value = await device('/status', ref, credential, status);
    assert.deepEqual(value, { error: status === 429 ? 'throttled' : 'unauthorized' });
  }
  pass();
} catch (error) {
  console.error('FAIL', step, error.name); // Never emit Playwright input or response bodies.
  process.exitCode = 1;
} finally {
  await browser?.close();
}
