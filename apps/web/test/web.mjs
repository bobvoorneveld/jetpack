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
  assert.match(await page.innerText("body"), /Enter exactly eight digits/);
  await click("Cancel");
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
  const inventory = { requests: [], reply: { json: { devices: [] } } };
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
    if (url.pathname === "/v1/devices") {
      const headers = request.headers();
      inventory.requests.push([
        request.method(), url.search, headers["x-jetpack-csrf"],
        headers["x-jetpack-account"], headers.authorization,
      ]);
      return route.fulfill(inventory.reply);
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
      ...(url.pathname.startsWith("/v1/auth/") ? [] : [headers["x-jetpack-account"]]),
    ]);
    const reply = replies.shift() ?? { status: 500 };
    if (reply.status === 204 && ["/v1/auth/login", "/v1/auth/passkey/login/verify"].includes(url.pathname)) session = true;
    if (reply.status === 204 && url.pathname === "/v1/auth/logout") session = false;
    return route.fulfill(reply);
  });
  await page.goto(origin);
  if (session) await page.locator(".field").waitFor();
  const button = (name) => page.getByRole("button", { name, exact: true });
  return { page, button, posts, replies, inventory };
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
for (const event of ["focus", "visibilitychange"]) {
  test(`expired session on ${event} clears private state and account controls`, async (t) => {
    const { page, button, replies } = await staging(t, true);
    await button("Canal loop").click();
    await button("Remove Mission").click();
    await button("Remove from demo").click();
    await button("Devices").click();
    await button("Pair device").click();
    await page.route("**/v1/me", (route) => route.fulfill({ status: 401 }));
    await page.evaluate((event) => {
      (event === "focus" ? window : document).dispatchEvent(new Event(event));
    }, event);
    await button("Sign in").waitFor();
    assert.equal(await page.locator(".field, aside, polyline, dialog[open]").count(), 0);
    assert.doesNotMatch(await page.innerText("body"), /Canal loop|Undo|Signed in|Explorer 01/);
  });
}

for (const event of ["focus", "visibilitychange"]) {
  test(`account identity replacement on ${event} clears private state before loading the new account`, async (t) => {
    const { page, button, replies } = await staging(t, true);
    await button("Canal loop").click();
    await button("Remove Mission").click();
    await button("Remove from demo").click();
    await button("Sectors").click();
    await button("Devices").click();
    await lookup({ page, button, replies }, invitation());
    await button("Cancel").click();
    await button("Add passkey").click();
    await page.getByLabel("Current password").fill(credentials.password);
    let universe;
    await page.route("**/universe.json", (route) => { universe = route; });
    await page.route("**/v1/me", (route) => route.fulfill({ json: { id: "replacement-user" } }));
    await page.evaluate((event) => {
      (event === "focus" ? window : document).dispatchEvent(new Event(event));
    }, event);
    await page.getByText("Sign in to explore your map.").waitFor();
    assert.equal(await page.locator(".field, aside, polyline, dialog[open], input[type=password]").count(), 0);
    assert.doesNotMatch(await page.innerText("body"), /Canal loop|Undo|Explorer 01|Passkey added/);
    assert.ok(universe, "replacement identity must request its own Universe");
    await universe.fulfill({ path: new URL("../private/universe.json", import.meta.url).pathname });
    await page.locator(".field").waitFor();
    assert.equal(await button("Sparks").getAttribute("aria-pressed"), "true");
    assert.ok(await button("Canal loop").isVisible());
    assert.equal(await button("Undo").count(), 0);
    await button("Devices").click();
    assert.equal(await button("Explorer 01").count(), 0);
  });
}

for (const method of ["password", "passkey"]) {
  test(`account identity replacement after ${method} login clears the original account`, async (t) => {
    const fixture = method === "passkey" ? await register(t) : await staging(t);
    const { page, button, replies } = fixture;
    if (method === "passkey") {
      replies.push({ status: 204 }, { json: { options: requestOptions, challengeId: "identity-login" } }, { status: 204 });
      await button("Log out").click();
      await button("Sign in").waitFor();
      await button(passkeyLogin).click();
    } else {
      replies.push({ status: 204 });
      await openLogin(fixture);
      await button("Sign in").click();
    }
    await page.locator(".field").waitFor();
    await button("Canal loop").click();
    await button("Remove Mission").click();
    await button("Remove from demo").click();
    await page.route("**/v1/me", (route) => route.fulfill({ json: { id: "replacement-user" } }));
    await page.evaluate(() => window.dispatchEvent(new Event("focus")));
    await button("Canal loop").waitFor();
    assert.equal(await button("Undo").count(), 0);
  });
}

test("explicit logout clears Mission edits, pairing and filters before signing back in", async (t) => {
  const fixture = await staging(t, true);
  const { page, button, replies } = fixture;
  await button("Canal loop").click();
  await button("Remove Mission").click();
  await button("Remove from demo").click();
  await button("Devices").click();
  await lookup({ page, button, replies }, invitation());
  await button("Cancel").click();
  await button("Sectors").click();
  replies.push({ status: 204 }, { status: 204 });
  await button("Log out").click();
  await button("Sign in").waitFor();
  assert.equal(await page.locator("aside, .field, polyline").count(), 0);
  assert.doesNotMatch(await page.innerText("body"), /Canal loop|Undo|Explorer 01/);
  await openLogin(fixture);
  await button("Sign in").click();
  await page.locator(".field").waitFor();
  assert.equal(await button("Sparks").getAttribute("aria-pressed"), "true");
  assert.ok(await button("Canal loop").isVisible());
  await button("Devices").click();
  assert.equal(await button("Explorer 01").count(), 0);
});

// Hold a completed response to exercise late continuations even when abort can
// no longer cancel network delivery. Production must check its request epoch too.
async function holdResponse(page, path) {
  await page.evaluate((path) => {
    const fetch = window.fetch;
    window.__release = undefined;
    window.__heldSignal = undefined;
    let held = false;
    window.fetch = async (...args) => {
      const response = await fetch(...args);
      if (!held && new URL(args[0], location.href).pathname === path) {
        held = true;
        window.__heldSignal = args[1]?.signal;
        await new Promise((resolve) => { window.__release = resolve; });
      }
      return response;
    };
  }, path);
}
async function releaseResponse(page) {
  const cancelled = await page.evaluate(() => {
    const cancelled = window.__heldSignal?.aborted === true;
    window.__release();
    return cancelled;
  });
  await page.evaluate(() => new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve))));
  return cancelled;
}

test("a focus recheck supersedes initial restore without leaving account controls busy", async (t) => {
  const { page, button } = await staging(t);
  let first;
  let checks = 0;
  await page.route("**/v1/me", (route) => {
    if (++checks === 1) { first = route; return; }
    return route.fulfill({ json: { id: "fixture-user" } });
  });
  const requested = page.waitForRequest("**/v1/me");
  await page.reload();
  await requested;
  await page.evaluate(() => window.dispatchEvent(new Event("focus")));
  await page.getByText("Signed in", { exact: true }).waitFor();
  assert.ok(await button("Log out").isEnabled(), "replacement session check releases initial busy state");
  await first.fulfill({ status: 401 }).catch(() => {});
  await page.evaluate(() => new Promise(requestAnimationFrame));
  assert.equal(await button("Sign in").count(), 0);
});

test("late session restore cannot revive a logged-out account", async (t) => {
  const { page, button, replies } = await staging(t, true);
  await holdResponse(page, "/v1/me");
  await page.evaluate(() => window.dispatchEvent(new Event("focus")));
  await page.waitForFunction(() => window.__release);
  replies.push({ status: 204 });
  await button("Log out").click();
  await button("Sign in").waitFor();
  const cancelled = await releaseResponse(page);
  assert.equal(await button("Log out").count(), 0, "stale restore must not sign back in");
  assert.equal(await page.locator(".field, aside").count(), 0);
  assert.equal(cancelled, true, "logout aborts prior session requests");
});

for (const path of ["/universe.json"]) {
  test(`session loss cancels ${path} and ignores its late success`, async (t) => {
    const fixture = await staging(t);
    const { page, button, replies } = fixture;
    await holdResponse(page, path);
    replies.push({ status: 204 });
    await openLogin(fixture);
    await button("Sign in").click();
    await page.waitForFunction(() => window.__release);
    await page.route("**/v1/me", (route) => route.fulfill({ status: 401 }));
    const checked = page.waitForResponse("**/v1/me");
    await page.evaluate(() => window.dispatchEvent(new Event("focus")));
    await checked;
    await page.getByText("Sign in to explore your map.").waitFor();
    const cancelled = await releaseResponse(page);
    assert.equal(await button("Log out").count(), 0, "stale auth must not sign back in");
    assert.equal(await page.locator(".field, aside").count(), 0);
    assert.equal(cancelled, true, "session loss aborts the previous account request");
    assert.ok(await button("Sign in").isEnabled());
  });
}

test("account identity replacement cancels a pending Universe and ignores its late success", async (t) => {
  const fixture = await staging(t);
  const { page, button, replies } = fixture;
  let releaseNew;
  let requests = 0;
  await page.route("**/universe.json", (route) => {
    if (++requests === 1) return route.fulfill({ json: [{ name: "old-account-only", device: "old-device", track: [[0, 0]] }] });
    releaseNew = route;
  });
  // Hold only the first response so a cancelled response can still finish late.
  await holdResponse(page, "/universe.json");
  replies.push({ status: 204 });
  await openLogin(fixture);
  await button("Sign in").click();
  await page.waitForFunction(() => window.__release);
  await page.route("**/v1/me", (route) => route.fulfill({ json: { id: "third-account" } }));
  await page.evaluate(() => window.dispatchEvent(new Event("focus")));
  await page.getByText("Sign in to explore your map.").waitFor();
  const cancelled = await releaseResponse(page);
  assert.equal(cancelled, true, "identity replacement aborts the old Universe request");
  assert.equal(await button("old-account-only").count(), 0);
  assert.equal(await page.locator(".field").count(), 0);
  assert.ok(releaseNew);
  await releaseNew.fulfill({ json: [{ name: "new-account-only", device: "new-device", track: [[1, 1]] }] });
  await button("new-account-only").waitFor();
  assert.equal(await button("old-account-only").count(), 0);
});

test("account identity replacement cancels pending passkey registration verification", async (t) => {
  const { page, button, replies, creationOptions } = await register(t);
  await holdResponse(page, "/v1/auth/passkey/register/verify");
  replies.push({ json: { options: creationOptions, challengeId: "replacement" } }, { status: 204 });
  await button("Add passkey").click();
  await page.getByLabel("Current password").fill(credentials.password);
  await button("Continue").click();
  await page.waitForFunction(() => window.__release);
  await page.route("**/v1/me", (route) => route.fulfill({ json: { id: "replacement-user" } }));
  await page.evaluate(() => window.dispatchEvent(new Event("focus")));
  await page.waitForFunction(() => !document.querySelector("dialog[open]"));
  assert.equal(await releaseResponse(page), true, "old-account verification is aborted");
  assert.doesNotMatch(await page.innerText("body"), /Passkey added/);
  assert.ok(await button("Log out").isEnabled());
});

test("focus return preserves a guest's pending password sign-in", async (t) => {
  const fixture = await staging(t);
  const { page, button, replies } = fixture;
  await holdResponse(page, "/v1/auth/login");
  replies.push({ status: 204 });
  await openLogin(fixture);
  await button("Sign in").click();
  await page.waitForFunction(() => window.__release);
  await page.evaluate(() => window.dispatchEvent(new Event("focus")));
  await page.evaluate(() => new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve))));
  const cancelled = await releaseResponse(page);
  await page.locator(".field").waitFor();
  assert.equal(cancelled, false, "a guest has no previous signed-in session to expire");
});

test("authenticator focus return preserves a guest's pending passkey sign-in", async (t) => {
  const { page, button, replies } = await register(t);
  replies.push(
    { status: 204 },
    { json: { options: requestOptions, challengeId: "focus-return" } },
    { status: 204 },
  );
  await button("Log out").click();
  await button("Sign in").waitFor();
  await page.route("**/v1/me", (route) => route.fulfill({ status: 401 }));
  await holdResponse(page, "/v1/auth/passkey/login/verify");
  await button(passkeyLogin).click();
  await page.waitForFunction(() => window.__release);
  await page.evaluate(() => window.dispatchEvent(new Event("focus")));
  await page.evaluate(() => new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve))));
  await page.unroute("**/v1/me");
  const cancelled = await releaseResponse(page);
  await page.locator(".field").waitFor();
  assert.equal(cancelled, false);
});

test("late passkey verification cannot revive an expired session or success notice", async (t) => {
  const { page, button, replies, creationOptions } = await register(t);
  await holdResponse(page, "/v1/auth/passkey/register/verify");
  replies.push({ json: { options: creationOptions, challengeId: "late" } }, { status: 204 });
  await button("Add passkey").click();
  await page.getByLabel("Current password").fill(credentials.password);
  await button("Continue").click();
  await page.waitForFunction(() => window.__release);
  await page.route("**/v1/me", (route) => route.fulfill({ status: 401 }));
  await page.evaluate(() => window.dispatchEvent(new Event("focus")));
  await button("Sign in").waitFor();
  const cancelled = await releaseResponse(page);
  assert.doesNotMatch(await page.innerText("body"), /Signed in|Passkey added/);
  assert.equal(await page.locator(".field, aside").count(), 0);
  assert.equal(cancelled, true);
  assert.ok(await button("Sign in").isEnabled());
});

for (const [label, payload] of [
  ["missing track", [{ name: "synthetic-malformed" }]],
  ["null Mission", [null]],
  ["invalid device", [{ name: "synthetic", device: {}, track: [] }]],
  ["short tuple", [{ name: "synthetic", device: "fixture", track: [[0]] }]],
]) {
  test(`malformed Universe (${label}) fails closed without rendering or crashing`, async (t) => {
    const fixture = await staging(t);
    const { page, button, replies } = fixture;
    const errors = [];
    page.on("pageerror", (error) => errors.push(error.message));
    await page.route("**/universe.json", (route) => route.fulfill({ json: payload }));
    replies.push({ status: 204 });
    await openLogin(fixture);
    await button("Sign in").click();
    await page.getByText("Session unavailable. Reload to try again.").waitFor();
    assert.equal(await page.locator(".field, aside, polyline").count(), 0);
    assert.deepEqual(errors, []);
  });
}

const credentials = { email: "pilot@example.test", password: "fixture-only" };
test("sign-in form appears only on demand with stable, labelled fields on reopen", async (t) => {
  const { page, button, posts } = await staging(t);
  for (const dismiss of ["Cancel", "Escape"]) {
    assert.equal(await page.locator("input[type=password]").count(), 0);
    // A manager scanning newly inserted fields should find them visible immediately.
    const firstScan = await page.evaluateHandle(() => {
      const scan = {};
      const observer = new MutationObserver(() => {
        const field = document.querySelector("input[type=password]");
        if (!field) return;
        scan.visible = field.checkVisibility();
        observer.disconnect();
      });
      observer.observe(document.body, { childList: true, subtree: true });
      return scan;
    });
    await button("Sign in").click();
    assert.equal(await firstScan.evaluate((scan) => scan.visible), true);
    const form = page.getByRole("dialog", { name: "Sign in" }).getByRole("form", { name: "Sign in" });
    assert.ok(await form.isVisible());
    assert.equal(await form.getAttribute("id"), "login");
    assert.equal(await form.getAttribute("name"), "login");
    assert.equal(await form.evaluate((el) => el.method), "dialog");
    assert.equal(await form.locator("input").count(), 2);
    for (const [label, type, token] of [
      ["Email", "email", "username"],
      ["Password", "password", "current-password"],
    ]) {
      const input = form.getByLabel(label, { exact: true });
      assert.ok(await input.isEditable());
      assert.ok(await input.isVisible());
      assert.equal(await input.getAttribute("id"), `login-${type}`);
      assert.equal(await input.getAttribute("name"), type);
      assert.equal(await input.getAttribute("type"), type);
      assert.equal(await input.getAttribute("autocomplete"), token);
      assert.equal(await input.inputValue(), "");
      await input.evaluate((el, value) => { el.value = value; }, credentials[type]);
    }
    if (dismiss === "Escape") await page.keyboard.press("Escape");
    else await button("Cancel").click();
    await form.waitFor({ state: "detached" });
  }
  assert.equal(posts.length, 0);
});
test("silent autofill submits the displayed login values and clears a rejected password", async (t) => {
  const { page, button, posts, replies } = await staging(t);
  replies.push({ status: 401 });
  await button("Sign in").click();
  const email = page.getByLabel("Email");
  const password = page.getByLabel("Password", { exact: true });
  const setSilently = (field, value) => field.evaluate((el, text) => { el.value = text; }, value);
  await setSilently(email, credentials.email);
  await setSilently(password, credentials.password);
  await password.press("Enter");
  await page.getByRole("alert").waitFor();
  assert.equal(posts.length, 1);
  assert.ok(posts[0][4].email === credentials.email && posts[0][4].password === credentials.password);
  assert.ok((await password.inputValue()) === "");
  assert.ok((await email.inputValue()) === credentials.email);
});
test("silent autofill survives editing the other field", async (t) => {
  const { page, button, posts, replies } = await staging(t);
  replies.push({ status: 204 });
  await button("Sign in").click();
  const email = page.getByLabel("Email");
  const password = page.getByLabel("Password", { exact: true });
  await password.evaluate((el, text) => { el.value = text; }, credentials.password);
  const retry = "retry@example.test";
  await email.fill(retry);
  assert.ok((await password.inputValue()) === credentials.password);
  await button("Sign in").click();
  await button("Log out").waitFor();
  assert.equal(posts.length, 1);
  assert.ok(posts[0][4].email === retry && posts[0][4].password === credentials.password);
  assert.equal(await page.evaluate(() => localStorage.length + sessionStorage.length), 0);
});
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
  return { ...fixture, creationOptions: options };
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
for (const stage of ["options", "verify"]) {
  for (const expired of [true, false]) {
    test(`registration ${stage} 401 rechecks session (${expired ? "expired" : "wrong password or challenge"})`, async (t) => {
      const { page, button, replies, creationOptions } = await register(t);
      let checks = 0;
      await page.route("**/v1/me", (route) => {
        checks++;
        return route.fulfill(expired ? { status: 401 } : { json: { id: "fixture-user" } });
      });
      if (stage === "verify") replies.push({ json: { options: creationOptions, challengeId: "retry" } });
      replies.push({ status: 401 });
      await button("Add passkey").click();
      await page.getByLabel("Current password").fill(credentials.password);
      await button("Continue").click();
      if (expired) {
        await button("Sign in").waitFor();
        assert.equal(await page.locator(".field, aside, dialog[open], input[type=password]").count(), 0);
      } else {
        await page.getByRole("alert").waitFor();
        assert.equal(await page.getByLabel("Current password").inputValue(), "");
        await button("Cancel").click();
        assert.ok(await button("Log out").isEnabled());
        assert.ok(await page.locator(".field").isVisible());
      }
      assert.equal(checks, 1, "401 must distinguish a rejected credential from session loss");
    });
  }
}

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

const id = Buffer.alloc(16, 1).toString("base64");
const fingerprint = Buffer.alloc(32, 2).toString("base64");
const owned = { deviceId: "fixture-device", fingerprint, name: "My explorer", model: "Lite" };
const inventoryRequest = (account = "fixture-user") => ["GET", "", "1", account, undefined];

test("account inventory is separate from demo filters and fails closed", async (t) => {
  const { page, button, inventory } = await staging(t, true);
  await button("Devices").click();
  const list = page.getByRole("region", { name: "Account devices" });
  await list.getByText("No paired devices.").waitFor();
  assert.deepEqual(inventory.requests, [inventoryRequest()]);
  inventory.reply = { json: { devices: [owned] } };
  await button("Refresh devices").click();
  await list.getByText(owned.name).waitFor();
  assert.match(await list.innerText(), /Lite/);
  assert.ok((await list.innerText()).includes(fingerprint));
  assert.equal(await button(owned.name).count(), 0);
  for (const reply of [
    { status: 403 },
    { json: { devices: [owned, owned] } },
    { json: { devices: [{ ...owned, fingerprint: "short" }] } },
    { contentType: "application/json", body: `{"devices":[],"devices":[${JSON.stringify(owned)}]}` },
  ]) {
    inventory.reply = reply;
    const response = page.waitForResponse("**/v1/devices");
    await button("Refresh devices").click();
    await response;
    await list.getByRole("alert").waitFor();
    assert.doesNotMatch(await list.innerText(), /My explorer|No paired devices/);
  }
  inventory.reply = { status: 401 };
  await button("Refresh devices").click();
  await button("Sign in").waitFor();
  assert.equal(await page.locator("aside").count(), 0);
});

test("account inventory ignores late responses after account replacement", async (t) => {
  const { page, button, inventory } = await staging(t, true);
  inventory.reply = { json: { devices: [owned] } };
  await holdResponse(page, "/v1/devices");
  await button("Devices").click();
  await page.waitForFunction(() => window.__release !== undefined);
  await page.route("**/v1/me", (route) => route.fulfill({ json: { id: "replacement" } }));
  await page.evaluate(() => window.dispatchEvent(new Event("focus")));
  await button("Canal loop").waitFor();
  inventory.reply = { json: { devices: [] } };
  await button("Devices").click();
  await page.getByText("No paired devices.").waitFor();
  assert.ok(await releaseResponse(page));
  assert.deepEqual(inventory.requests, [inventoryRequest(), inventoryRequest("replacement")]);
  assert.doesNotMatch(await page.innerText("aside"), /My explorer/);
});

for (const reconcile of [false, true]) {
  test(`inventory rechecks the cookie without focus before ${reconcile ? "reconciliation" : "display"}`, async (t) => {
    const { page, button, inventory, posts, replies, expiresAt } = reconcile
      ? await waiting(t) : await staging(t, true);
    if (reconcile) {
      replies.push({ json: { state: "confirmed", expiresAt } }, { status: 504 });
      await page.clock.fastForward(5000);
      await button("Finish pairing").waitFor();
    }
    inventory.reply = { json: { devices: [owned] } };
    await holdResponse(page, "/v1/devices");
    await button(reconcile ? "Finish pairing" : "Devices").click();
    await page.waitForFunction(() => window.__release !== undefined);
    await page.route("**/v1/me", (route) => route.fulfill({ json: { id: "replacement" } }));
    await releaseResponse(page);
    await page.waitForFunction(() => /Canal loop|My explorer|Device paired/.test(document.body.innerText));
    assert.doesNotMatch(await page.innerText("body"), /My explorer|Device paired/);
    await button("Canal loop").waitFor();
    assert.equal(posts.filter(([, path]) => path === "/v1/devices/pair").length, reconcile ? 1 : 0);
  });
}

for (const scenario of ["lost", "timeout", "other fingerprint", "account changed", "gateway 504"]) {
  test(`P4 reconciles enrollment once against account inventory: ${scenario}`, async (t) => {
    const { page, button, replies, expiresAt, inventory } = await waiting(t);
    replies.push({ json: { state: "confirmed", expiresAt } });
    if (scenario !== "lost") replies.push({ status: 504 });
    await page.clock.fastForward(5000);
    await button("Finish pairing").waitFor();
    const device = scenario === "other fingerprint"
      ? { ...owned, fingerprint: Buffer.alloc(32, 3).toString("base64") }
      : owned;
    inventory.reply = { json: { devices: [device] } };
    if (scenario === "timeout") await holdResponse(page, "/v1/devices/pair");
    if (scenario === "account changed") await holdResponse(page, "/v1/devices");
    if (scenario === "lost")
      await page.route("**/v1/devices/pair", (route) => route.abort(), { times: 1 });
    let submissions = 0;
    page.on("request", (request) => {
      if (request.url().endsWith("/v1/devices/pair")) submissions++;
    });
    await button("Finish pairing").click();
    if (scenario === "timeout") {
      await page.waitForFunction(() => window.__release !== undefined);
      await page.clock.fastForward(16000);
      assert.ok(await releaseResponse(page));
    }
    if (scenario === "account changed") {
      await page.waitForFunction(() => window.__release !== undefined);
      await page.route("**/v1/me", (route) => route.fulfill({ json: { id: "replacement" } }));
      await page.evaluate(() => window.dispatchEvent(new Event("focus")));
      await button("Canal loop").waitFor();
      assert.ok(await releaseResponse(page));
      assert.doesNotMatch(await page.innerText("body"), /Device paired|My explorer/);
    } else if (scenario === "other fingerprint") {
      await page.getByText(/could not be verified/).waitFor();
      assert.doesNotMatch(await page.innerText("aside"), /Device paired/);
    } else {
      await page.getByText("Device paired", { exact: true }).waitFor();
      await button("Close").click();
      await page.getByText(owned.name).waitFor();
    }
    assert.deepEqual(inventory.requests, [inventoryRequest(), inventoryRequest()]);
    assert.equal(submissions, 1);
  });
}

for (const status of [401, 409, 410, 503, 504]) {
  test(`P4 treats HTTP ${status} before local expiry on enrollment`, async (t) => {
    const { page, button, posts, replies, expiresAt, inventory } = await waiting(t);
    replies.push({ json: { state: "confirmed", expiresAt } }, { status });
    await page.clock.fastForward(5000);
    await button("Finish pairing").waitFor();
    inventory.reply = { json: { devices: [owned] } };
    await holdResponse(page, "/v1/devices/pair");
    await button("Finish pairing").click();
    await page.waitForFunction(() => window.__release !== undefined);
    // Jump the wall clock without firing the invitation timer first.
    await page.clock.setSystemTime(new Date(expiresAt * 1000));
    assert.equal(await releaseResponse(page), false);
    await page.waitForFunction(() => /Sign in|Device paired|could not be verified/.test(document.body.innerText));
    if (status === 401) {
      assert.ok(await button("Sign in").isVisible());
      assert.equal(await page.locator("aside,dialog[open]").count(), 0);
    } else if (status === 504) {
      assert.ok(await page.getByText("Device paired", { exact: true }).isVisible());
    } else {
      assert.match(await page.innerText("aside"), /could not be verified/);
    }
    assert.equal(inventory.requests.length, status === 504 ? 2 : 1);
    assert.equal(posts.filter(([, path]) => path === "/v1/devices/pair").length, 1);
  });
}

test("P4 ignores a stale 401 after cancellation", async (t) => {
  const { page, button, replies } = await waiting(t);
  await holdResponse(page, "/v1/pairings/status");
  replies.push({ status: 401 }, { status: 204 });
  await page.clock.fastForward(5000);
  await page.waitForFunction(() => window.__release !== undefined);
  await button("Cancel").click();
  await page.locator("aside dialog[open]").waitFor({ state: "detached" });
  assert.ok(await releaseResponse(page));
  assert.ok(await button("Log out").isVisible());
});

const code = "00123456";
const comparison = "009876";
function invitation(seconds = 240) {
  return {
    id,
    fingerprint,
    name: "Explorer 01",
    model: "Jetpack Lite",
    expiresAt: Math.floor(Date.now() / 1000) + seconds,
  };
}
async function lookup({ page, button, replies }, data) {
  replies.push({ json: data });
  await button("Pair device").click();
  await page.fill("aside input", code);
  await button("Check code").click();
  assert.equal(
    await page.locator("aside input").count(),
    0,
    "valid eight-digit lookup must leave code entry",
  );
  await page.getByText(data.name, { exact: true }).waitFor();
}

test("P4 requires explicit approval, physical confirmation and a matching enrollment receipt", async (t) => {
  const fixture = await staging(t, true);
  const { page, button, posts, replies } = fixture;
  await button("Devices").click();
  const data = invitation();
  const { expiresAt } = data;
  await page.clock.install();
  await lookup(fixture, data);
  const dialog = page.locator("aside dialog[open]");
  assert.match(await dialog.innerText(), /Jetpack Lite/);
  assert.ok((await dialog.innerText()).includes(fingerprint));
  assert.equal(posts.length, 1);
  const approved = { state: "approved", comparison, expiresAt };
  replies.push(
    { json: approved },
    { json: approved },
    { json: { state: "confirmed", expiresAt } },
    { status: 201, json: { deviceId: "fixture-device", fingerprint } },
  );
  await button("Approve device").click();
  await page.getByText(comparison, { exact: true }).waitFor();
  assert.match(await dialog.innerText(), /physical button/i);
  assert.equal(posts.length, 2);
  const firstPoll = page.waitForResponse("**/v1/pairings/status");
  await page.clock.fastForward(5000);
  await firstPoll;
  await page.getByText("Still waiting for physical confirmation.").waitFor();
  assert.equal(await button("Finish pairing").count(), 0);
  await page.clock.fastForward(5000);
  fixture.inventory.reply = { json: { devices: [owned] } };
  await button("Finish pairing").click();
  await page.getByText("Device paired", { exact: true }).waitFor();
  assert.deepEqual(
    posts,
    [
      ["pairings/lookup", { code }],
      ["pairings/approve", { id, fingerprint }],
      ["pairings/status", { id }],
      ["pairings/status", { id }],
      ["devices/pair", { id }],
    ].map(([path, body]) => [
      "POST",
      `/v1/${path}`,
      "1",
      "application/json",
      body,
      "fixture-user",
    ]),
  );
  await button("Close").click();
  await page.getByText(owned.name).waitFor();
  assert.deepEqual(fixture.inventory.requests, [inventoryRequest(), inventoryRequest()]);
  assert.equal(await button(data.name).count(), 0);
});

async function waiting(t) {
  const fixture = await staging(t, true);
  const { page, button, replies } = fixture;
  await button("Devices").click();
  await page.clock.install();
  const data = invitation();
  await lookup(fixture, data);
  replies.push({
    json: { state: "approved", comparison, expiresAt: data.expiresAt },
  });
  await button("Approve device").click();
  await page.getByText(comparison, { exact: true }).waitFor();
  return { ...fixture, expiresAt: data.expiresAt };
}

test("P4 reports authoritative expiry even before the local clock catches up", async (t) => {
  const { page, replies, expiresAt } = await waiting(t);
  replies.push({ json: { state: "expired", expiresAt } });
  await page.clock.fastForward(5000);
  const alert = page.locator("aside [role=alert]");
  await alert.waitFor();
  assert.match(await alert.innerText(), /timed out/);
  assert.doesNotMatch(await page.innerText("aside"), /009876|Explorer 01/);
});

test("P4 rejects malformed, duplicate, foreign or expired lookup fields", async (t) => {
  const { page, button, replies, posts } = await staging(t, true);
  await button("Devices").click();
  const data = invitation();
  for (const reply of [
    { json: { ...data, id: fingerprint } },
    { json: { ...data, fingerprint: fingerprint.slice(0, -1) } },
    { json: { ...data, ownerId: "foreign" } },
    { json: invitation(-1) },
    { json: invitation(600) },
    {
      contentType: "application/json",
      body: `{"\\u0069d":"other",${JSON.stringify(data).slice(1)}`,
    },
    { status: 404 },
    { status: 429 },
    { status: 503 },
  ]) {
    replies.push(reply);
    await button("Pair device").click();
    await page.fill("aside input", code);
    await button("Check code").click();
    await page.locator("aside [role=alert]").waitFor();
    assert.equal(await button("Approve device").count(), 0);
    assert.doesNotMatch(await page.innerText("aside"), /Explorer 01/);
    await button("Close").click();
  }
  assert.ok(posts.every((post) => post[1] === "/v1/pairings/lookup"));
});

test("P4 Escape dismisses lookup but cancels approval and aborts a pending poll", async (t) => {
  const { page, button, replies, posts, expiresAt } = await waiting(t);
  await holdResponse(page, "/v1/pairings/status");
  replies.push({ json: { state: "confirmed", expiresAt } }, { status: 204 });
  await page.clock.fastForward(5000);
  await page.waitForFunction(() => window.__release !== undefined);
  await page.keyboard.press("Escape");
  await page.locator("aside dialog[open]").waitFor({ state: "detached" });
  assert.deepEqual(posts.at(-1), [
    "POST",
    "/v1/pairings/cancel",
    "1",
    "application/json",
    { id },
    "fixture-user",
  ]);
  await lookup({ page, button, replies }, invitation());
  assert.ok(await releaseResponse(page));
  assert.equal(await button("Finish pairing").count(), 0);
  await page.keyboard.press("Escape");
  await page.clock.fastForward(10000);
  assert.equal(posts.length, 5);
});

test("P4 local expiry aborts a stuck status and never enrolls late confirmation", async (t) => {
  const { page, posts, replies, expiresAt } = await waiting(t);
  await holdResponse(page, "/v1/pairings/status");
  replies.push({ json: { state: "confirmed", expiresAt } });
  await page.clock.fastForward(5000);
  await page.waitForFunction(() => window.__release !== undefined);
  await page.clock.fastForward(240000);
  await page.getByText(/timed out/).waitFor();
  assert.ok(await releaseResponse(page));
  assert.equal(posts.length, 3);
  assert.doesNotMatch(
    await page.innerText("aside"),
    /Explorer 01|009876|Finish pairing/,
  );
});

test("P4 rejects a mismatched receipt without retrying enrollment", async (t) => {
  const { page, button, posts, replies, expiresAt } = await waiting(t);
  replies.push(
    { json: { state: "confirmed", expiresAt } },
    {
      status: 201,
      json: {
        deviceId: "other",
        fingerprint: Buffer.alloc(32, 3).toString("base64"),
      },
    },
  );
  await page.clock.fastForward(5000);
  await button("Finish pairing").click();
  await page.getByText(/could not be verified/).waitFor();
  await page.clock.fastForward(10000);
  assert.equal(posts.length, 4);
  assert.doesNotMatch(
    await page.innerText("aside"),
    /Device paired|Explorer 01/,
  );
});

test("P4 cancelling lookup preserves a delayed focus check for a replacement account", async (t) => {
  const { page, button, posts } = await staging(t, true);
  await button("Devices").click();
  await button("Pair device").click();
  await page.fill("aside input", code);
  await page.route("**/v1/me", (route) =>
    route.fulfill({ json: { id: "replacement" } }),
  );
  await holdResponse(page, "/v1/me");
  await page.evaluate(() => window.dispatchEvent(new Event("focus")));
  await page.waitForFunction(() => window.__release !== undefined);

  let pending, universe;
  await page.route("**/v1/me", (route) => { pending = route; });
  await page.route("**/universe.json", (route) => { universe = route; });
  const verification = page.waitForRequest("**/v1/me");
  await button("Check code").click();
  await verification;
  await button("Cancel").click();
  await pending.fulfill({ json: { id: "fixture-user" } });
  await releaseResponse(page);
  await page.locator(".field").waitFor({ state: "detached" });
  assert.equal(await page.locator(".field, aside, polyline, dialog[open]").count(), 0,
    "cancelling lookup must not leave the previous account's map visible");
  assert.deepEqual(posts, []);
  await universe.fulfill({ path: new URL("../private/universe.json", import.meta.url).pathname });
  await button("Canal loop").waitFor();
});

test("P4 never sends approval for a replacement account", async (t) => {
  const fixture = await staging(t, true);
  const { page, button, posts } = fixture;
  await button("Devices").click();
  await lookup(fixture, invitation());
  await page.route("**/v1/me", (route) =>
    route.fulfill({ json: { id: "replacement" } }),
  );
  await button("Approve device").click();
  await button("Canal loop").waitFor();
  assert.equal(posts.length, 1);
  assert.equal(await page.locator("dialog[open]").count(), 0);
});

test("P4 401 clears the session and comparison", async (t) => {
  const { page, button, replies } = await waiting(t);
  replies.push({ status: 401 });
  await page.clock.fastForward(5000);
  await button("Sign in").waitFor();
  assert.equal(await page.locator("aside,dialog[open]").count(), 0);
});

test("P4 stalled identity verification times out without sending approval", async (t) => {
  const fixture = await staging(t, true);
  const { page, button, posts } = fixture;
  await button("Devices").click();
  await page.clock.install();
  await lookup(fixture, invitation());
  await holdResponse(page, "/v1/me");
  await button("Approve device").click();
  await page.waitForFunction(() => window.__release !== undefined);
  await page.clock.fastForward(16000);
  assert.equal(await button("Close").isVisible(), true);
  await releaseResponse(page);
  assert.equal(posts.length, 1);
});
