// Real browser -> isolated HTTPS fixture -> local API -> disposable PostgreSQL.
// Started only by apps/api/infra/smoke.py with JETPACK_BROWSER_TEST=1.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { createServer } from "node:https";
import { request } from "node:http";
import { chromium } from "playwright-core";
import chrome from "@sparticuz/chromium";

const origin = new URL(process.env.JETPACK_BROWSER_ORIGIN);
assert.equal(origin.hostname, "localhost");
const apiPort = Number(process.env.JETPACK_TEST_PORT);
assert.ok(apiPort >= 1024 && apiPort !== 18080);
const expected = { id: process.env.JETPACK_BROWSER_USER.toUpperCase() };
const call = (path, headers = {}, method = "GET", body) => new Promise((resolve, reject) => {
  const upstream = request({ hostname: "127.0.0.1", port: apiPort, path, headers, method }, (response) => {
    const chunks = [];
    response.on("data", (chunk) => chunks.push(chunk));
    response.on("end", () => resolve({ status: response.statusCode, headers: response.headers, body: Buffer.concat(chunks) }));
    response.on("error", reject);
  });
  upstream.on("error", reject);
  upstream.setTimeout(10000, () => upstream.destroy(new Error("API timeout")));
  upstream.end(body);
});
const server = createServer({
  cert: readFileSync(process.env.JETPACK_BROWSER_CERT),
  key: readFileSync(process.env.JETPACK_BROWSER_KEY),
}, async (req, res) => {
  try {
    if (req.url.startsWith("/v1/") || req.url === "/health") {
      const chunks = [];
      for await (const chunk of req) chunks.push(chunk);
      if (req.method === "POST") assert.equal(req.headers.origin, origin.origin);
      const reply = await call(req.url, req.headers, req.method, Buffer.concat(chunks));
      res.writeHead(reply.status, reply.headers).end(reply.body);
    } else if (req.url === "/universe.json") {
      const reply = await call("/v1/me", { cookie: req.headers.cookie || "" });
      if (reply.status !== 200) return res.writeHead(401, { "Cache-Control": "no-store" }).end();
      res.writeHead(200, { "Content-Type": "application/json", "Cache-Control": "no-store" })
        .end(readFileSync(new URL("../private/universe.json", import.meta.url)));
    } else if (req.url === "/") {
      res.writeHead(200, { "Content-Type": "text/html", "Cache-Control": "no-store" })
        .end(readFileSync(new URL("../dist/index.html", import.meta.url)));
    } else res.writeHead(404).end();
  } catch { res.writeHead(502).end(); }
});
await new Promise((resolve, reject) => {
  server.once("error", reject);
  server.listen(Number(origin.port), "127.0.0.1", resolve);
});
let browser;
try {
  browser = await chromium.launch({
    executablePath: await chrome.executablePath(),
    args: [...chrome.args.filter((arg) => !arg.startsWith("--ignore-certificate-errors") &&
      !["--disable-web-security", "--allow-running-insecure-content", "--disable-site-isolation-trials"].includes(arg) &&
      !arg.startsWith("--disable-features=")),
      `--ignore-certificate-errors-spki-list=${process.env.JETPACK_BROWSER_SPKI}`],
  });
  const context = await browser.newContext({ ignoreHTTPSErrors: false });
  // No external tiles/network; /v1 is never intercepted or synthesized.
  await context.route("**/*", (route) => new URL(route.request().url()).origin === origin.origin
    ? route.continue() : route.abort());
  const page = await context.newPage();
  page.setDefaultTimeout(10000);
  const errors = [];
  page.on("pageerror", (error) => errors.push(error.message));
  const button = (name) => page.getByRole("button", { name, exact: true });
  const me = () => page.evaluate(async () => {
    const response = await fetch("/v1/me");
    return { status: response.status, body: response.ok ? await response.json() : null };
  });
  await page.goto(origin.href);
  assert.equal(await page.evaluate(() => isSecureContext), true);
  assert.deepEqual(await me(), { status: 401, body: null });
  await button("Sign in").click();
  const dialog = page.getByRole("dialog");
  await dialog.getByLabel("Email").fill("alice@example.test");
  await dialog.getByLabel("Password", { exact: true }).fill("synthetic-only");
  await button("Sign in").click();
  await page.locator(".field").waitFor();
  assert.deepEqual(await me(), { status: 200, body: expected });
  const cdp = await context.newCDPSession(page);
  await cdp.send("WebAuthn.enable");
  const { authenticatorId } = await cdp.send("WebAuthn.addVirtualAuthenticator", {
    options: { protocol: "ctap2", transport: "internal", hasResidentKey: true,
      hasUserVerification: true, isUserVerified: true, automaticPresenceSimulation: true },
  });
  await button("Add passkey").click();
  await page.getByLabel("Current password").fill("synthetic-only");
  await button("Continue").click();
  await page.getByText("Passkey added.", { exact: true }).waitFor();
  const { credentials } = await cdp.send("WebAuthn.getCredentials", { authenticatorId });
  assert.equal(credentials.length, 1);
  assert.equal(credentials[0].rpId, "localhost");
  assert.equal(credentials[0].isResidentCredential, true);
  const original = (await context.cookies()).find((cookie) => cookie.name === "__Host-jetpack");
  assert.ok(original?.secure && original.httpOnly && original.sameSite === "Strict");
  assert.equal(await page.evaluate(() => document.cookie.includes("__Host-jetpack")), false);
  await button("Log out").click();
  await button("Sign in with passkey").waitFor();
  assert.deepEqual(await me(), { status: 401, body: null });
  assert.equal((await context.cookies()).some((cookie) => cookie.name === "__Host-jetpack"), false);
  // Replaying the pre-logout browser cookie must fail at the real API.
  assert.equal((await call("/v1/me", { cookie: `__Host-jetpack=${original.value}` })).status, 401);
  await button("Sign in with passkey").click();
  await page.locator(".field").waitFor();
  assert.deepEqual(await me(), { status: 200, body: expected });
  const renewed = (await context.cookies()).find((cookie) => cookie.name === "__Host-jetpack");
  assert.ok(renewed?.secure && renewed.httpOnly && renewed.sameSite === "Strict");
  assert.notEqual(renewed.value, original.value);
  await page.reload();
  await page.locator(".field").waitFor();
  assert.deepEqual(await me(), { status: 200, body: expected });
  assert.equal(await page.evaluate(() => localStorage.length + sessionStorage.length), 0);
  assert.deepEqual(errors, []);
  console.log("PASS real HTTPS browser registration, durable logout, passkey login, reload and /v1/me retain account UUID");
} finally {
  await browser?.close();
  await new Promise((resolve) => server.close(resolve));
}
