import test from "node:test";
import assert from "node:assert/strict";
import { chromium } from "playwright-core";
import chrome from "@sparticuz/chromium";
import { mkdirSync } from "node:fs";
const evidence = process.env.JETPACK_EVIDENCE || ".evidence";
mkdirSync(evidence, { recursive: true });
test("inspect the synthetic universe and change layers", async (t) => {
  const { page } = await staging(t, true);
  await page.setViewportSize({ width: 1100, height: 740 });
  const errors = [];
  page.on("pageerror", (e) => errors.push(e.message));
  assert.deepEqual(errors, []);
  assert.match(await page.innerText("body"), /Demo/);
  const click = (name) =>
    page.getByRole("button", { name, exact: true }).click({ timeout: 1500 });
  await page.screenshot({ path: `${evidence}/desktop.png` });
  const count = () => page.locator("polygon.visited").count();
  const tiles = page.locator(".field image");
  assert.ok((await tiles.count()) > 0, "missing Groningen basemap");
  assert.match(
    await tiles.first().getAttribute("href"),
    /openstreetmap.org\/14\//,
  );
  assert.equal(
    await page
      .locator('a[href="https://www.openstreetmap.org/copyright"]')
      .count(),
    1,
  );
  const sparks = await count();
  assert.ok(sparks > 0);
  await click("Sectors");
  assert.match(
    await tiles.first().getAttribute("href"),
    /openstreetmap.org\/13\//,
  );
  assert.ok((await count()) > 0 && (await count()) < sparks);
  await click("Sparks");
  assert.equal(await count(), sparks);
  await click("Canal loop");
  assert.equal(await page.locator("polyline").count(), 1);
  await click("All Missions");
  assert.equal(await page.locator("polyline").count(), 3);
  await page.setViewportSize({ width: 375, height: 720 });
  await click("Devices");
  assert.equal(await page.getByText("Pair device").count(), 1);
  await click("Pair device");
  await page.fill("aside input", "111111");
  await click("Check code");
  assert.match(await page.innerText("body"), /Code not recognized/);
  await page.fill("aside input", "483291");
  await click("Check code");
  await click("Confirm pairing");
  assert.match(await page.innerText("body"), /Demo device paired/);
  await click("Close");
  await click("Explorer 01");
  assert.equal(await count(), 0);
  await click("iPhone");
  assert.equal(await page.locator("polyline").count(), 1);
  assert.ok(
    await page.evaluate(
      () => document.documentElement.scrollWidth <= innerWidth,
    ),
  );
  await page.screenshot({ path: `${evidence}/mobile.png`, fullPage: true });
  await click("Exit demo");
  assert.equal(await count(), 0);
  assert.doesNotMatch(await page.innerText("body"), /iPhone|Canal loop/);
  await click("Open demo");
  assert.equal(await count(), sparks);
  assert.deepEqual(errors, []);
});
for (const recovery of ["switching layers", "reopening the demo", "signing back in"]) {
  test(`tile warning clears after ${recovery}`, async (t) => {
    const fixture = await staging(t, true);
    const { page, button, replies } = fixture;
    const warning = page.getByText("Map tiles unavailable");
    // The staging fixture blocks external requests until the tiles recover.
    await warning.waitFor();
    await page.route("https://tile.openstreetmap.org/**", (route) =>
      route.fulfill({
        contentType: "image/svg+xml",
        body: '<svg xmlns="http://www.w3.org/2000/svg" width="1" height="1"/>',
      }),
    );
    await page.evaluate(() => {
      const observer = new MutationObserver(() => {
        for (const tile of document.querySelectorAll(".field image")) {
          tile.onload = () => tile.setAttribute("data-loaded", "");
        }
      });
      observer.observe(document.body, { childList: true, subtree: true });
    });
    if (recovery === "switching layers") {
      await button("Sectors").click();
    } else if (recovery === "reopening the demo") {
      await button("Exit demo").click();
      await button("Open demo").click();
    } else {
      replies.push({ status: 204 }, { status: 204 });
      await button("Log out").click();
      await openLogin(fixture);
      await button("Sign in").click();
    }
    await page.locator(".field image[data-loaded]").first().waitFor();
    await page.locator(".field image:not([data-loaded])").first().waitFor({ state: "detached" });
    assert.equal(await warning.count(), 0);
  });
}
// Synthetic same-origin API fixtures, not a live staging integration.
async function staging(t, session = false) {
  const browser = await chromium.launch({
    args: chrome.args,
    executablePath: await chrome.executablePath(),
  });
  t.after(() => browser.close());
  const page = await browser.newPage({ viewport: { width: 360, height: 720 } });
  page.setDefaultTimeout(2500);
  const origin = "https://jetpack.test";
  const posts = [];
  const replies = [];
  await page.route("**/*", (route) => {
    const request = route.request();
    const url = new URL(request.url());
    if (url.origin !== origin) return route.abort();
    if (url.pathname === "/")
      return route.fulfill({
        path: new URL("../dist/index.html", import.meta.url).pathname,
      });
    if (url.pathname === "/v1/me" && request.method() === "GET") {
      return route.fulfill(
        session
          ? { status: 200, json: { id: "fixture-user" } }
          : { status: 401 },
      );
    }
    if (url.pathname === "/universe.json")
      return route.fulfill({
        path: new URL("../private/universe.json", import.meta.url).pathname,
      });
    const headers = request.headers();
    posts.push([
      request.method(),
      url.pathname,
      headers["x-jetpack-csrf"],
      headers["content-type"],
      request.postDataJSON(),
    ]);
    return route.fulfill(replies.shift() ?? { status: 500 });
  });
  await page.goto(origin);
  if (session) await page.locator(".field").waitFor();
  const button = (name) => page.getByRole("button", { name, exact: true });
  return { page, button, posts, replies };
}
const post = (action, body) => [
  "POST",
  `/v1/auth/${action}`,
  "1",
  "application/json",
  body,
];

test("restore a staging session without replacing the synthetic demo", async (t) => {
  const { page, button, posts, replies } = await staging(t, true);
  await page.getByText("Signed in", { exact: true }).waitFor();
  assert.match(await page.innerText("header"), /synthetic demo/i);
  assert.equal(await page.locator("polyline").count(), 3);
  await button("Exit demo").click();
  assert.doesNotMatch(await page.innerText("body"), /Signed out/);
  replies.push({ status: 503 }, { status: 204 });
  await button("Log out").click();
  await page.getByRole("alert").waitFor();
  await button("Log out").click();
  await button("Sign in").waitFor();
  assert.deepEqual(posts, [post("logout", {}), post("logout", {})]);
});
const credentials = { email: "pilot@example.test", password: "fixture-only" };
async function openLogin({ page, button }) {
  await button("Sign in").click();
  const dialog = page.getByRole("dialog");
  assert.ok(await dialog.isVisible(), "Sign in opens a dialog");
  await page.screenshot({ path: `${evidence}/login.png` });
  const email = dialog.getByLabel("Email");
  const password = dialog.getByLabel("Password", { exact: true });
  assert.equal(await email.getAttribute("autocomplete"), "username");
  assert.equal(await password.getAttribute("autocomplete"), "current-password");
  await email.fill(credentials.email);
  await password.fill(credentials.password);
  assert.ok(await dialog.evaluate((el) => el.scrollWidth <= el.clientWidth));
  return dialog;
}
test("login retries rejected credentials and keeps the demo open", async (t) => {
  const fixture = await staging(t);
  const { page, posts, replies, button } = fixture;
  replies.push(
    { status: 403, json: { mustChangePassword: false } },
    { status: 204 },
  );
  const dialog = await openLogin(fixture);
  await button("Sign in").click();
  await dialog.getByRole("alert").waitFor();
  await dialog
    .getByLabel("Password", { exact: true })
    .fill(credentials.password);
  await button("Sign in").click();
  await button("Log out").waitFor();
  await page.locator(".field").waitFor();
  await page.screenshot({ path: `${evidence}/signed-in.png` });
  assert.match(await page.innerText("header"), /Signed in/);
  assert.equal(await page.locator("polyline").count(), 3);
  assert.deepEqual(posts, [
    post("login", credentials),
    post("login", credentials),
  ]);
  assert.equal(
    await page.evaluate(() => localStorage.length + sessionStorage.length),
    0,
  );
  assert.equal(await page.locator("input[type=password]").count(), 0);
});
test("temporary password requires a confirmed replacement and fresh login", async (t) => {
  const fixture = await staging(t);
  const { page, posts, replies, button } = fixture;
  replies.push(
    { status: 403, json: { mustChangePassword: true } },
    { status: 204 },
    { status: 204 },
  );
  const dialog = await openLogin(fixture);
  await button("Sign in").click();
  await dialog.getByRole("heading", { name: "Change password" }).waitFor();
  assert.doesNotMatch(await page.innerText("header"), /Signed in/);
  await page.screenshot({ path: `${evidence}/change.png` });
  const replacement = dialog.getByLabel("New password", { exact: true });
  const confirmation = dialog.getByLabel("Confirm new password");
  assert.equal(
    await dialog.locator('[autocomplete="new-password"]').count(),
    2,
  );
  const change = button("Change password");
  const newPassword = "x".repeat(15);
  await replacement.fill(newPassword.slice(1));
  await confirmation.fill(newPassword.slice(1));
  await change.click();
  assert.equal(await replacement.evaluate((el) => el.validity.tooShort), true);
  await replacement.fill(newPassword);
  await confirmation.fill("y".repeat(15));
  await change.click();
  assert.match(await dialog.getByRole("alert").innerText(), /match/);
  assert.equal(posts.length, 1);
  await confirmation.fill(newPassword);
  await change.click();
  await dialog.getByText(/sign in again/i).waitFor();
  const password = dialog.getByLabel("Password", { exact: true });
  assert.equal(await password.inputValue(), "");
  assert.deepEqual(posts, [
    post("login", credentials),
    post("change-password", { ...credentials, newPassword }),
  ]);
  await password.fill(newPassword);
  await button("Sign in").click();
  await button("Log out").waitFor();
  assert.deepEqual(
    posts[2],
    post("login", { email: credentials.email, password: newPassword }),
  );
});
test("guests receive no missions, controls or map requests", async (t) => {
  const { page, button } = await staging(t);
  await button("Sign in").waitFor();
  assert.equal(await page.locator(".field,aside,polyline").count(), 0);
  assert.doesNotMatch(
    await page.innerText("body"),
    /Open demo|Universe|Devices/,
  );
  assert.ok(!(await page.content()).includes("Canal loop"));
  assert.equal(
    await page.evaluate(
      () =>
        performance
          .getEntriesByType("resource")
          .filter((e) => /universe.json|openstreetmap/.test(e.name)).length,
    ),
    0,
  );
});
test("removing a sample Mission requires explicit confirmation", async (t) => {
  const { page, button } = await staging(t, true);
  await button("Canal loop").click();
  assert.equal(await button("Remove Mission").count(), 1);
  await button("Remove Mission").click();
  const modal = page.getByRole("dialog");
  assert.match(await modal.innerText(), /Canal loop/);
  await modal.getByText("Cancel").click();
  assert.equal(await page.locator("polyline").count(), 1);
  await button("Remove Mission").click();
  await modal.getByText("Remove from demo").click();
  assert.equal(await button("Canal loop").count(), 0);
  assert.equal(await page.locator("polyline").count(), 2);
  await button("Undo").click();
  assert.equal(await page.locator("polyline").count(), 3);
});
async function register(t) {
  const fixture = await staging(t, true);
  const { page, posts, replies, button } = fixture;
  const cdp = await page.context().newCDPSession(page);
  await cdp.send("WebAuthn.enable");
  await cdp.send("WebAuthn.addVirtualAuthenticator", {
    options: {
      protocol: "ctap2",
      transport: "internal",
      hasResidentKey: true,
      hasUserVerification: true,
      isUserVerified: true,
      automaticPresenceSimulation: true,
    },
  });
  const options = {
    rp: { id: "jetpack.test", name: "Jetpack" },
    user: { id: "dXNlcg", name: credentials.email, displayName: "Pilot" },
    challenge: Buffer.alloc(32, 1).toString("base64url"),
    pubKeyCredParams: [{ type: "public-key", alg: -7 }],
    authenticatorSelection: {
      residentKey: "required",
      userVerification: "required",
    },
  };
  replies.push({ json: { options, challengeId: "creation" } }, { status: 204 });
  assert.ok(
    await button("Add passkey").isVisible(),
    "signed-in user can add a passkey",
  );
  await button("Add passkey").click();
  const password = page.getByLabel("Current password");
  assert.equal(await password.getAttribute("type"), "password");
  await password.fill(credentials.password);
  await button("Continue").click();
  await page.getByText("Passkey added.").waitFor();
  assert.equal(await page.locator("input[type=password]").count(), 0);
  const credential = posts[1][4].credential;
  assert.deepEqual(posts, [
    post("passkey/register/options", { password: credentials.password }),
    post("passkey/register/verify", { credential, challengeId: "creation" }),
  ]);
  assert.ok(credential.response.attestationObject);
  checkClient(credential, "webauthn.create", options.challenge);
  return fixture;
}
function checkClient(credential, type, challenge) {
  assert.equal(credential.type, "public-key");
  const data = JSON.parse(
    Buffer.from(credential.response.clientDataJSON, "base64url"),
  );
  assert.equal(data.type, type);
  assert.equal(data.challenge, challenge);
  assert.equal(data.origin, "https://jetpack.test");
}
test("register a discoverable passkey with current password", async (t) => {
  await register(t);
});
const passkeyLogin = "Sign in with passkey";
const requestOptions = {
  rpId: "jetpack.test",
  challenge: Buffer.alloc(32, 2).toString("base64url"),
  userVerification: "required",
};
test("return with a passkey after logout", async (t) => {
  const { page, posts, replies, button } = await register(t);
  assert.equal(await button(passkeyLogin).count(), 0);
  replies.push(
    { status: 204 },
    { json: { options: requestOptions, challengeId: "request" } },
    { status: 204 },
  );
  await button("Log out").click();
  await button("Sign in").waitFor();
  assert.equal(await button("Add passkey").count(), 0);
  assert.equal(await page.locator(".field").count(), 0);
  assert.ok(
    await button(passkeyLogin).isVisible(),
    "guest has a passkey action",
  );
  await button(passkeyLogin).click();
  await page.locator(".field").waitFor();
  const credential = posts[4][4].credential;
  assert.deepEqual(posts.slice(2), [
    post("logout", {}),
    post("passkey/login/options", {}),
    post("passkey/login/verify", { credential, challengeId: "request" }),
  ]);
  assert.equal(credential.id, posts[1][4].credential.id);
  assert.ok(credential.response.signature);
  checkClient(credential, "webauthn.get", requestOptions.challenge);
  assert.equal(await button(passkeyLogin).count(), 0);
});
test("cancel pending passkey login and fall back to password", async (t) => {
  const fixture = await staging(t);
  const { page, posts, replies, button } = fixture;
  const cdp = await page.context().newCDPSession(page);
  await cdp.send("WebAuthn.enable");
  await cdp.send("WebAuthn.addVirtualAuthenticator", {
    options: {
      protocol: "ctap2",
      transport: "internal",
      automaticPresenceSimulation: false,
    },
  });
  replies.push(
    { json: { options: requestOptions, challengeId: "pending" } },
    { status: 204 },
  );
  const ready = page.waitForResponse(/login\/options$/);
  await button(passkeyLogin).click();
  await ready;
  assert.ok(
    await button("Cancel").isVisible(),
    "can cancel while waiting for authenticator",
  );
  await button("Cancel").click();
  await page.getByText(/cancelled/i).waitFor();
  assert.equal(await page.locator(".field").count(), 0);
  await openLogin(fixture);
  await button("Sign in").click();
  await page.locator(".field").waitFor();
  assert.deepEqual(posts, [
    post("passkey/login/options", {}),
    post("login", credentials),
  ]);
});
test("unsupported browsers offer only password sign-in", async (t) => {
  const { page, button } = await staging(t);
  await page.addInitScript(() => {
    delete PublicKeyCredential.parseRequestOptionsFromJSON;
  });
  await page.reload();
  await button("Sign in").waitFor();
  assert.equal(await button(passkeyLogin).count(), 0);
  await button("Sign in").click();
  await page.getByLabel("Email").waitFor();
});
test("rejected registration clears password and preserves session", async (t) => {
  const { page, button, replies, posts } = await staging(t, true);
  replies.push({ status: 403, body: "private detail" });
  await button("Add passkey").click();
  const password = page.getByLabel("Current password");
  await password.fill(credentials.password);
  await button("Continue").click();
  await page.getByRole("alert").waitFor();
  assert.equal(await password.inputValue(), "");
  assert.doesNotMatch(await page.innerText("body"), /private detail/);
  await button("Cancel").click();
  assert.equal(posts.length, 1);
  assert.ok(await button("Log out").isEnabled());
  assert.ok(await page.locator(".field").isVisible());
});
test("rejected assertion never reloads private demo", async (t) => {
  const { page, button, replies, posts } = await register(t);
  replies.push(
    { status: 204 },
    { json: { options: requestOptions, challengeId: "rejected" } },
    { status: 401, body: "private detail" },
  );
  await button("Log out").click();
  await button(passkeyLogin).waitFor();
  const requests = [];
  page.on("request", (r) => requests.push(r.url()));
  await button(passkeyLogin).click();
  const message = await page.getByRole("alert").innerText();
  assert.match(message, /password/);
  assert.doesNotMatch(message, /private detail/);
  assert.equal(posts.at(-1)[1], "/v1/auth/passkey/login/verify");
  assert.ok(await button("Sign in").isEnabled());
  assert.equal(await page.locator(".field").count(), 0);
  assert.ok(!requests.some((url) => /universe.json|openstreetmap/.test(url)));
});
