import test from "node:test";
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { chromium } from "playwright-core";
import chrome from "@sparticuz/chromium";
import { mkdirSync, readdirSync } from "node:fs";
const evidence = process.env.JETPACK_EVIDENCE || ".evidence";
mkdirSync(evidence, { recursive: true });
const owner = "aaaaaaaa-1111-4111-8111-111111111111";
const other = "bbbbbbbb-2222-4222-8222-222222222222";
const first = "cccccccc-1111-4111-8111-111111111111";
const second = "dddddddd-2222-4222-8222-222222222222";
const index = [
  { id: first, startUtcMs: 86400000, durationMs: 65000, fixCount: 3 },
  { id: second, startUtcMs: 0, durationMs: 3000, fixCount: 2 },
];
const tracks = {
  [first]: [[[1, 1], [1.001, 1.001]], [[1.03, 1.02]]],
  [second]: [[[1.04, 1.04], [1.041, 1.041]]],
};
function saved(route, ownerIndex = index) {
  const request = route.request();
  const accountId = request.headers()["x-jetpack-account"]?.toUpperCase();
  const id = new URL(request.url()).pathname.split("/")[3]?.toLowerCase();
  return route.fulfill({ json: id
    ? { accountId, id: id.toUpperCase(), segments: tracks[id] }
    : { accountId, missions: accountId === owner.toUpperCase() ? ownerIndex : index.slice(1) },
  });
}
const firstLabel = "Mission 1 · 1970-01-02 00:00:00 UTC";
const replacementLabel = "Mission 1 · 1970-01-01 00:00:00 UTC";
test("private map draws only owner segments and isolates a selected Mission", async (t) => {
  const { page, button, reads, external } = await staging(t, true);
  assert.deepEqual(reads, ["/v1/missions", `/v1/missions/${first}`, `/v1/missions/${second}`]
    .map(path => ["GET", path, "1", owner, undefined]));
  assert.deepEqual(external, []);
  assert.doesNotMatch(await page.innerText("body"), /demo|Canal loop|Remove Mission/i);
  assert.match(await page.innerText("aside"), /1:05 · 3 fixes/);
  assert.equal(await page.locator("polyline").count(), 2);
  assert.equal(await page.locator("circle.singleton").count(), 1);
  await button(firstLabel).click();
  assert.equal(await button(firstLabel).getAttribute("aria-pressed"), "true");
  const path = page.locator("polyline");
  assert.equal(await path.count(), 1);
  const points = await path.evaluate(el => Array.from(el.points, p => [p.x, p.y]));
  assert.equal(points.length, 2);
  assert.ok(points[1][0] > points[0][0] && points[1][1] < points[0][1]);
  assert.equal(await page.locator("circle.singleton").count(), 1);
  assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
  await page.screenshot({path: `${evidence}/mobile.png`, fullPage: true});
  await page.setViewportSize({ width: 1100, height: 740 });
  await button("All Missions").click();
  assert.equal(await path.count(), 2);
  await page.screenshot({path: `${evidence}/desktop.png`});
  await button("Devices").click();
  await button("Pair device").click();
  await page.fill("aside input", "111111");
  await button("Check code").click();
  assert.match(await page.innerText("body"), /Enter exactly eight digits/);
  await button("Cancel").click();
  assert.deepEqual(external, []);
});

test("owner reload adds a newly committed Mission without changing the other account's map", async (t) => {
  const ownerIndex = index.slice(1);
  const { page, button, reads } = await staging(t, true, { ownerIndex });
  const rows = page.getByRole("button", { name: /^Mission \d+ ·/ });
  async function checkMap(account, ids, sparks, sectors) {
    await page.locator(".field").waitFor();
    assert.deepEqual(reads.splice(0), ["/v1/missions", ...ids.map(id => `/v1/missions/${id}`)]
      .map(path => ["GET", path, "1", account, undefined]));
    const hasNewMission = ids.includes(first);
    assert.deepEqual(await rows.evaluateAll(nodes => nodes.map(node => node.getAttribute("aria-label"))),
      hasNewMission ? [firstLabel, "Mission 2 · 1970-01-01 00:00:00 UTC"] : [replacementLabel]);
    for (const [layer, count] of [["Sparks", sparks], ["Sectors", sectors]]) {
      await button(layer).click();
      assert.equal(await page.locator("polygon.visited").count(), count);
      assert.equal(await page.locator("circle.singleton").count(), hasNewMission ? 1 : 0);
    }
  }
  await checkMap(owner, [second], 1, 1);
  ownerIndex.unshift(index[0]); // Simulate finalization while the old map is open.
  await page.reload();
  await checkMap(owner, [first, second], 5, 3);

  await page.route("**/v1/me", route => route.fulfill({ json: { id: other } }));
  await page.reload();
  await checkMap(other, [second], 1, 1);
});

test("Mission timestamps beyond Date range leave both routes available", async (t) => {
  const { page, button } = await staging(t, true);
  const missions = index.map((entry, i) => ({ ...entry, startUtcMs: i ? 8640000000000001 : null }));
  await page.route("**/v1/missions", route => route.fulfill({
    contentType: "application/json",
    body: JSON.stringify({ accountId: owner, missions }).replace("null", "9223372036854775807"),
  }));
  await button("Refresh Missions").click();
  await page.getByText("Loading Missions…").waitFor({ state: "hidden" });
  assert.equal(await page.locator("polyline").count(), 2);
  for (const n of [1, 2]) await button(`Mission ${n} · Start time unavailable`).click();
  assert.equal(await page.locator("polyline").count(), 1);
});

test("empty Mission list replaces the private map without losing device access", async (t) => {
  const { page, button } = await staging(t, true);
  await page.route("**/v1/missions", route => route.fulfill({ json: { accountId: owner, missions: [] } }));
  await button("Refresh Missions").click();
  await page.getByText("No saved Missions yet.").waitFor();
  assert.equal(await page.locator("polyline, polygon, .row").count(), 0);
  await button("Devices").click();
  await page.getByText("No paired devices.").waitFor();
});

test("a failed or inconsistent read never exposes a partial map; refresh can recover", async (t) => {
  const { page, button } = await staging(t, true);
  const detail = { accountId: owner, id: second, segments: tracks[second] };
  for (const [path, reply] of [
    ["", { status: 403 }],
    ["", { json: { accountId: other, missions: index } }],
    ["", { json: { accountId: owner, missions: [null] } }],
    ["", { json: { accountId: owner, missions: [index[0], {...index[0], id: first.toUpperCase()}] } }],
    ["", { json: { accountId: owner, missions: [{...index[0], durationMs: -1}] } }],
    [`/${second}`, { status: 500 }],
    [`/${second}`, { json: {...detail, accountId: other} }],
    [`/${second}`, { json: {...detail, id: first} }],
    [`/${second}`, { json: {...detail, segments: [[[1, 2]]]} }],
    [`/${second}`, { json: {...detail, segments: [[[1, 2], [181, 2]]]} }],
    [`/${second}`, { json: {...detail, segments: [[[1, 2], [1]]]} }],
    [`/${second}`, { contentType: "application/json", body: `{"accountId":"${other}",${JSON.stringify(detail).slice(1)}` }],
  ]) {
    await page.route(`**/v1/missions${path}`, route => route.fulfill(reply), { times: 1 });
    const response = page.waitForResponse(`**/v1/missions${path}`);
    await button("Refresh Missions").click();
    await response;
    await page.getByText("Could not load Missions.").waitFor();
    assert.equal(await page.locator("polyline, polygon, .row").count(), 0);
    assert.ok(await button("Devices").isVisible());
  }
  await button("Refresh Missions").click();
  await button(firstLabel).waitFor();
  await page.route(`**/v1/missions/${first}`, route => route.fulfill({status: 401}));
  await button("Refresh Missions").click();
  await button("Sign in").waitFor();
  assert.equal(await page.locator("main").count(), 0);
});

test("Mission budget rejects aggregate streamed bytes before parsing the excess body", async (t) => {
  const { page, button } = await staging(t, true);
  await page.evaluate(({ owner, tracks }) => {
    const original = window.fetch, parse = JSON.parse;
    window.largeParses = 0;
    JSON.parse = (text, ...args) => {
      if (text.length >= 8 * 1024 * 1024) window.largeParses++;
      return parse(text, ...args);
    };
    window.fetch = async (url, options) => {
      const id = url.split("/").at(-1);
      if (!tracks[id]) return original(url, options);
      const detail = JSON.stringify({ accountId: owner, id, segments: tracks[id] });
      return new Response(detail.padEnd(8 * 1024 * 1024), {
        headers: { "Content-Type": "application/json" },
      });
    };
  }, { owner, tracks });
  await button("Refresh Missions").click();
  await page.locator(".row, [role=alert]").first().waitFor();
  assert.ok(await page.evaluate(() => window.largeParses <= 1));
  assert.ok(await page.getByText("Could not load Missions.").isVisible());
});

test("Mission deadline aborts a stalled detail before the overall timeout", async (t) => {
  const { page, button } = await staging(t, true);
  await page.route("**/v1/missions", route => route.fulfill({ json: { accountId: owner, missions: [index[0]] } }));
  await page.clock.install();
  await holdResponse(page, `/v1/missions/${first}`);
  await button("Refresh Missions").click();
  await page.waitForFunction(() => window.__release);
  await page.clock.fastForward(16000);
  assert.ok(await page.getByText("Could not load Missions.").isVisible());
  assert.ok(await releaseResponse(page));
  await page.getByText("Could not load Missions.").waitFor();
});

test("Mission loading keeps Devices usable", async (t) => {
  const { page, button } = await staging(t, true);
  await holdResponse(page, "/v1/missions");
  await button("Refresh Missions").click();
  await page.waitForFunction(() => window.__release);
  assert.ok(await button("Devices").isVisible());
  await button("Devices").click();
  await page.getByText("No paired devices.").waitFor();
  await releaseResponse(page);
  await page.locator("polyline").first().waitFor();
  assert.ok(await button("Pair device").isVisible());
});

test("Mission pool loads 300 recordings at 200 ms each in list order", async (t) => {
  const { page, button } = await staging(t, true);
  const missions = Array.from({ length: 300 }, (_, i) => ({
    ...index[0], id: `${first.slice(0, -4)}${String(i).padStart(4, '0')}`,
  }));
  await page.route("**/v1/missions", route => route.fulfill({ json: { accountId: owner, missions } }));
  let active = 0, peak = 0;
  const starts = [];
  await page.route("**/v1/missions/*", async route => {
    starts.push(performance.now());
    const id = route.request().url().split("/").at(-1);
    peak = Math.max(peak, ++active);
    await new Promise(resolve => setTimeout(resolve, id === missions[0].id ? 350 : 200));
    active--;
    await route.fulfill({ json: { accountId: owner, id, segments: tracks[first] } });
  });
  await button("Refresh Missions").click();
  await page.getByText("Loading Missions…").waitFor();
  await page.waitForTimeout(1300);
  assert.ok(starts.length <= 20, `burst of ${starts.length} in 1.3 seconds`);
  assert.ok(peak > 1 && peak <= 4, `peak ${peak}`);
  await button(firstLabel).waitFor({ timeout: 50000 });
  assert.equal(await page.locator(".row").count(), 301);
  assert.equal(await page.locator(".row").nth(1).getAttribute("aria-label"), firstLabel);
  assert.ok(peak <= 4);
  assert.equal(starts.length, 300);
  assert.ok(starts.every((time, i) => i < 16 || time - starts[i - 16] >= 1000));
});

test("Mission 429 backs off and retries, but stops on persistent throttling", async (t) => {
  const { page, button } = await staging(t, true);
  const attempts = [];
  await page.route(`**/v1/missions/${second}`, route => {
    attempts.push(performance.now());
    if (attempts.length === 2) return saved(route);
    return route.fulfill({ status: 429, headers: { "Retry-After": "1" } });
  });
  await button("Refresh Missions").click();
  await button(firstLabel).waitFor({ timeout: 5000 });
  assert.ok(attempts[1] - attempts[0] >= 950);
  await button("Refresh Missions").click();
  await page.getByText("Could not load Missions.").waitFor({ timeout: 6500 });
  assert.equal(attempts.length, 5);
  assert.equal(await page.locator("polyline, .row").count(), 0);
});

for (const event of ["focus", "visibilitychange"]) {
  test(`Mission cooldown survives same-owner ${event}`, async (t) => {
    const { page, button } = await staging(t, true);
    const starts = [];
    await page.route("**/v1/missions", route => {
      starts.push(performance.now());
      if (starts.length === 1) return route.fulfill({ status: 429, headers: { "Retry-After": "2" } });
      return saved(route);
    });
    const rejected = page.waitForResponse("**/v1/missions");
    await button("Refresh Missions").click();
    await rejected;
    await page.waitForTimeout(100);
    const checked = page.waitForResponse("**/v1/me");
    await page.evaluate(event => (event === "focus" ? window : document).dispatchEvent(new Event(event)), event);
    await checked;
    await button(firstLabel).waitFor({ timeout: 4000 });
    assert.equal(starts.length, 2);
    assert.ok(starts[1] - starts[0] >= 2000);
  });
}

test("Mission 429 backoff is cancelled on logout", async (t) => {
  const { page, button, replies } = await staging(t, true);
  await page.clock.install();
  let attempts = 0;
  await page.route("**/v1/missions", route => {
    attempts++;
    return route.fulfill({ status: 429 });
  });
  const response = page.waitForResponse("**/v1/missions");
  await button("Refresh Missions").click();
  await response;
  await page.clock.fastForward(250);
  assert.ok(await page.getByText("Loading Missions…").isVisible());
  replies.push({ status: 204 });
  await button("Log out").click();
  await button("Sign in").waitFor();
  await page.clock.fastForward(5000);
  assert.equal(attempts, 1);
});

test("Mission refresh expires when final identity verification ignores abort", async (t) => {
  const { page, button } = await staging(t, true);
  await page.clock.install();
  await holdResponse(page, "/v1/me");
  await button("Refresh Missions").click();
  await page.waitForFunction(() => window.__release);
  await page.clock.fastForward(61000);
  assert.ok(await page.getByText("Could not load Missions.").isVisible());
  assert.ok(await releaseResponse(page));
  assert.equal(await page.locator("polyline, .row").count(), 0);
  await button("Refresh Missions").click();
  await button(firstLabel).waitFor();
});

test("Mission detail rechecks the cookie before display without focus", async (t) => {
  const { page, button } = await staging(t, true);
  await holdResponse(page, `/v1/missions/${second}`);
  await button("Refresh Missions").click();
  await page.waitForFunction(() => window.__release);
  assert.equal(await page.locator("polyline, polygon, .row").count(), 0);
  await page.route("**/v1/me", route => route.fulfill({ json: { id: other } }));
  await releaseResponse(page);
  await button(replacementLabel).waitFor();
  assert.equal(await button(firstLabel).count(), 0);
});


test("Sparks and Sectors count independent coverage without bridging pauses or trips", async (t) => {
  const { page, button, reads } = await staging(t, true);
  const cells = page.locator("polygon.visited");
  assert.equal(await cells.count(), 5);
  assert.match(await page.innerText("footer"), /5 Sparks visited/);
  assert.match(await page.innerText(".field"), / m| km/);
  await button(firstLabel).click();
  assert.equal(await cells.count(), 4);
  await button("Sectors").click();
  assert.equal(await cells.count(), 2);
  await button("All Missions").click();
  assert.equal(await cells.count(), 3);
  assert.match(await page.innerText("footer"), /3 Sectors visited/);
  assert.equal(reads.length, 3);
});

async function loadSingleAndEmpty({ page, button }) {
  await page.route("**/v1/missions", route => route.fulfill({ json: {
    accountId: owner, missions: [{ ...index[0], fixCount: 1 }, { ...index[1], fixCount: 0 }],
  } }));
  for (const id of [first, second]) {
    await page.route(`**/v1/missions/${id}`, route => route.fulfill({ json: {
      accountId: owner, id, segments: id === first ? [[[1, 1]]] : [],
    } }));
  }
  await button("Refresh Missions").click();
  await page.getByText("1:05 · 1 fix", { exact: true }).waitFor();
}

test("visited cell labels use singular only at one in English and Dutch", async (t) => {
  const fixture = await staging(t, true);
  const { page, button } = fixture;
  const actual = [];
  async function collect() {
    for (const layer of ["Sparks", "Sectors"]) {
      await button(layer).click();
      for (const language of ["English", "Nederlands"]) {
        await button(language).click();
        actual.push(await page.locator("footer span:not([data-cluster])").allInnerTexts());
      }
    }
    await button("English").click();
  }
  await collect();
  await loadSingleAndEmpty(fixture);
  await button(firstLabel).click();
  await collect();
  await button("Mission 2 · 1970-01-01 00:00:00 UTC").click();
  await page.getByText("No recorded positions.").waitFor();
  await collect();
  assert.deepEqual(actual, [
    ["5 Sparks visited"], ["5 Sparks bezocht"], ["3 Sectors visited"], ["3 Sectors bezocht"],
    ["1 Spark visited"], ["1 Spark bezocht"], ["1 Sector visited"], ["1 Sector bezocht"],
    ["0 Sparks visited"], ["0 Sparks bezocht"], ["0 Sectors visited"], ["0 Sectors bezocht"],
  ]);
});

test("Mission buttons expose duration and fixes in the English and Dutch accessibility tree", async (t) => {
  const fixture = await staging(t, true);
  const { page, button } = fixture;
  const cdp = await page.context().newCDPSession(page);
  const actual = [];
  async function collect() {
    for (const language of ["English", "Nederlands"]) {
      await button(language).click();
      const { nodes } = await cdp.send("Accessibility.getFullAXTree");
      const rows = nodes.filter(node => node.role?.value === "button" && /^Mission \d+ · /.test(node.name?.value));
      assert.equal(rows.length, 2);
      actual.push(rows.map(row => row.description?.value));
    }
    await button("English").click();
  }
  await collect();
  await loadSingleAndEmpty(fixture);
  await button(firstLabel).click();
  await collect();
  assert.deepEqual(actual, [
    ["1:05 · 3 fixes", "0:03 · 2 fixes"],
    ["1:05 · 3 gps-punten", "0:03 · 2 gps-punten"],
    ["1:05 · 1 fix", "0:03 · 0 fixes"],
    ["1:05 · 1 gps-punt", "0:03 · 0 gps-punten"],
  ]);
});

test("Galaxy draws exactly the ten exterior edges of two adjacent core cells", async (t) => {
  const { page, button } = await staging(t, true);
  const width = 360 / (15247 * 8);
  const north = Math.asinh(Math.tan(53.21938073 * Math.PI / 180));
  const segments = [-1, 0, 1].flatMap(r => {
    const lat = Math.atan(Math.sinh(north - r * Math.sqrt(0.75) * width * Math.PI / 180)) * 180 / Math.PI;
    return (r ? [-0.5, 0.5, 1.5] : [-1, 0, 1, 2]).map(x => [[6.56821468 + x * width, lat]]);
  });
  await page.route("**/v1/missions", route => route.fulfill({ json: {
    accountId: owner, missions: [{ ...index[0], fixCount: segments.length }],
  }}));
  await page.route(`**/v1/missions/${first}`, route => route.fulfill({ json: { accountId: owner, id: first, segments } }));
  await button("Refresh Missions").click();
  const path = await page.locator(".cluster").getAttribute("d");
  assert.match(await page.innerText("footer"), /Galaxy · 2/);
  const rings = await page.locator("polygon.visited").evaluateAll(cells => cells
    .filter(cell => cell.isPointInFill(new DOMPoint(350, 260)) || cell.isPointInFill(new DOMPoint(450, 260)))
    .map(cell => cell.getAttribute("points").split(" ").slice(0, 6)));
  assert.equal(rings.length, 2);
  const edges = vertices => vertices.map((a, i) => [a, vertices[(i + 1) % vertices.length]].sort().join(":"));
  const all = rings.flatMap(edges);
  const exterior = all.filter(edge => all.indexOf(edge) === all.lastIndexOf(edge));
  assert.equal(exterior.length, 10);
  assert.match(path, /^M.*Z$/);
  assert.deepEqual(edges(path.slice(1, -1).split(" ")).sort(), exterior.sort());
});

test("Galaxy outline and totals use all saved Missions, even when filtered", async (t) => {
  const { page, button } = await staging(t, true);
  const segments = Array.from({length: 21}, (_,i) => [[1,1+i/1000],[1.02,1+i/1000]]);
  await page.route("**/v1/missions", route => route.fulfill({ json: {
    accountId: owner, missions: [{...index[0], fixCount: 42}, index[1]],
  }}));
  await page.route(`**/v1/missions/${first}`, route => route.fulfill({ json: { accountId: owner, id: first, segments } }));
  await button("Refresh Missions").click();
  await button(firstLabel).waitFor();
  const core = page.locator(".cluster");
  assert.equal(await core.count(), 1);
  assert.match(await page.innerText("footer"), /Galaxy · 42/);
  await button("Mission 2 · 1970-01-01 00:00:00 UTC").click();
  assert.match(await page.innerText("footer"), /Galaxy · 42/);
  assert.equal(await page.locator("polyline").count(), 1);
  await button("Sectors").click();
  assert.match(await page.innerText("footer"), /Galaxy · 0/);
  assert.equal(await core.count(), 0);
});

test("grid work limits do not crash the page or suppress the other layer", async (t) => {
  const { page, button } = await staging(t, true);
  const errors = [];
  page.on("pageerror", () => errors.push("runtime error"));
  await page.route(`**/v1/missions/${second}`, route => route.fulfill({ json: {
    accountId: owner, id: second, segments: [[[-100, 0], [100, 0]]],
  }}));
  await button("Refresh Missions").click();
  await button(firstLabel).waitFor();
  assert.match(await page.innerText(".field"), /too large/);
  assert.equal(await page.locator("polygon").count(), 0);
  await button("Sectors").click();
  assert.match(await page.innerText("footer"), /Sectors visited/);
  assert.deepEqual(errors, []);
});

for (const event of ["focus", "visibilitychange"]) {
  test(`foreground ${event} masks private content synchronously until replacement`, async (t) => {
    const { page, button } = await staging(t, true);
    await button("Devices").click();
    await page.getByText("No paired devices.").waitFor();
    await button("Pair device").click();
    await page.route("**/v1/me", route => route.fulfill({ json: { id: other } }));
    await holdResponse(page, "/v1/me");
    const visible = await page.evaluate(event => {
      (event === "focus" ? window : document).dispatchEvent(new Event(event));
      return [...document.querySelectorAll("main, polyline, aside, dialog[open]")]
        .filter(el => el.checkVisibility()).map(el => el.tagName);
    }, event);
    assert.deepEqual(visible, []);
    await page.waitForFunction(() => window.__release);
    assert.equal(await page.locator("main:visible, dialog[open]:visible").count(), 0);
    await releaseResponse(page);
    await button(replacementLabel).waitFor();
    assert.equal(await button(firstLabel).count(), 0);
  });
}

test("foreground cancels stalled Mission work immediately and resumes after verification", async (t) => {
  const { page, button } = await staging(t, true);
  await holdResponse(page, `/v1/missions/${first}`);
  await button("Refresh Missions").click();
  await page.waitForFunction(() => window.__release);
  let pending;
  await page.route("**/v1/me", route => { pending = route; }, { times: 1 });
  const verification = page.waitForRequest("**/v1/me");
  await page.evaluate(() => window.dispatchEvent(new Event("focus")));
  await verification;
  assert.ok(await releaseResponse(page));
  assert.equal(await page.locator("main:visible").count(), 0);
  await pending.fulfill({ json: { id: owner } });
  await button(firstLabel).waitFor();
});

test("foreground timeout clears the session even if fetch ignores abort", async (t) => {
  const { page, button } = await staging(t, true);
  await page.clock.install();
  await holdResponse(page, "/v1/me");
  await page.evaluate(() => window.dispatchEvent(new Event("focus")));
  await page.waitForFunction(() => window.__release);
  await page.clock.fastForward(11000);
  assert.ok(await button("Sign in").isVisible());
  assert.ok(await releaseResponse(page));
  assert.equal(await page.locator("main").count(), 0);
});

test("account UUID capitalization alone preserves Mission and layer selection", async (t) => {
  const { page, button, reads } = await staging(t, true);
  await button(firstLabel).click();
  await button("Sectors").click();
  await page.route("**/v1/me", route => route.fulfill({ json: { id: owner.toUpperCase() } }));
  await holdResponse(page, "/v1/me");
  await page.evaluate(() => window.dispatchEvent(new Event("focus")));
  await page.waitForFunction(() => window.__release);
  await releaseResponse(page);
  assert.equal(await button(firstLabel).getAttribute("aria-pressed"), "true");
  assert.equal(await button("Sectors").getAttribute("aria-pressed"), "true");
  assert.equal(reads.length, 3);
});

test("embedded iOS Delta and favicon render under a data-only image policy", async (t) => {
  const { page, external, posts } = await staging(t, false, {
    policy: "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self'; img-src data:",
  });
  assert.deepEqual(readdirSync(new URL("../dist/", import.meta.url)), ["index.html"]);
  assert.ok(await page.locator("header img").isVisible(), "visible Delta PNG");
  assert.equal(await page.locator("header svg").count(), 0);
  for (const [selector, size, hash] of [
    ["header img", 600, "a37c6b5807f135fa2bbdbed5f82b4c57418bf2673793fe1b376b4fb857f2d765"],
    ["link[rel=icon]", 1024, "7b3a68f083ee8a8dae2b4582d9e89bcc0369e08955cd76d98b7ab69a142d625f"],
  ]) {
    const { url, width, corner, opaque } = await page.locator(selector).evaluate(async el => {
      const img = el instanceof HTMLImageElement ? el : new Image();
      if (el.href) img.src = el.href;
      await img.decode();
      const ctx = new OffscreenCanvas(32, 32).getContext("2d");
      ctx.drawImage(img, 0, 0, 32, 32);
      const pixels = ctx.getImageData(0, 0, 32, 32).data;
      return { url: img.src, width: img.naturalWidth, corner: pixels[3],
        opaque: pixels.some((v, i) => i % 4 === 3 && v === 255) };
    });
    assert.ok(url.startsWith("data:image/png;base64,"));
    assert.equal(createHash("sha256").update(url.split(",")[1], "base64").digest("hex"), hash);
    assert.equal(width, size);
    assert.equal(corner, selector === "header img" ? 0 : 255);
    assert.ok(opaque);
  }
  assert.deepEqual([...external, ...posts], []);
});

for (const locale of ["nl", "nl-NL", "nl-BE", "fr-FR"]) {
  test(`language preference ${locale} and signed-out switch`, async (t) => {
    const { page, button, posts, external } = await staging(t, false, { locale });
    const dutch = locale.startsWith("nl");
    assert.equal(await page.getAttribute("html", "lang"), dutch ? "nl" : "en");
    assert.ok(await button(dutch ? "Inloggen" : "Sign in").isVisible());
    assert.ok(await button("Nederlands").isVisible());
    assert.ok(await button("English").isVisible());
    await button("Nederlands").click();
    assert.equal(await button("Nederlands").getAttribute("aria-pressed"), "true");
    assert.match(await page.innerText(".welcome"), /Log in om je kaart te bekijken/);
    assert.ok(await button("Inloggen met een passkey").isVisible());
    await button("English").click();
    assert.equal(await page.getAttribute("html", "lang"), "en");
    assert.ok(await button("Sign in").isVisible());
    assert.deepEqual([...posts, ...external], []);
  });
}

test("Dutch account dialogs, temporary password and errors", async (t) => {
  const { page, button, replies } = await staging(t, false, { locale: "nl-NL" });
  assert.ok(await button("Inloggen").isVisible());
  await button("Inloggen").click();
  const dialog = page.getByRole("dialog", { name: "Inloggen" });
  await dialog.getByLabel("E-mailadres").fill(credentials.email);
  await dialog.getByLabel("Wachtwoord").fill(credentials.password);
  replies.push({ status: 401 }, { status: 403, json: { mustChangePassword: true } });
  await dialog.getByRole("button", { name: "Inloggen" }).click();
  assert.match(await dialog.getByRole("alert").innerText(), /Controleer je e-mailadres en wachtwoord/);
  await dialog.getByLabel("Wachtwoord").fill(credentials.password);
  await dialog.getByRole("button", { name: "Inloggen" }).click();
  await page.getByRole("dialog", { name: "Wachtwoord wijzigen" }).waitFor();
  await page.getByLabel("Nieuw wachtwoord", { exact: true }).fill("fixture-new-password");
  await page.getByLabel("Herhaal je nieuwe wachtwoord").fill("fixture-other-password");
  await button("Wachtwoord wijzigen").click();
  assert.equal(await page.getByRole("alert").innerText(), "De wachtwoorden komen niet overeen.");
  await button("Annuleren").click();
});

test("Dutch map, Mission details, empty and failed reads switch in place", async (t) => {
  const { page, button, reads } = await staging(t, true, { locale: "nl-BE" });
  assert.ok(await page.getByRole("navigation", { name: "Kaartlaag" }).isVisible());
  assert.ok(await page.getByRole("img", { name: "Routes van alle Missions" }).isVisible());
  assert.match(await page.innerText(".field"), /\d,\d km/);
  assert.match(await page.innerText("aside"), /1:05 · 3 gps-punten/);
  const label = "Mission 1 · 2 januari 1970 00:00:00 UTC";
  await button(label).click();
  await button("Sectors").click();
  assert.equal(await page.locator(".field svg").getAttribute("aria-label"), label);
  assert.equal(await page.innerText("footer b"), label);
  assert.match(await page.innerText("footer"), /Sectors bezocht/);
  assert.match(await page.innerText("footer"), /Galaxy · \d+ \(alle Missions\)/);
  await button("English").click();
  assert.equal(await button(firstLabel).getAttribute("aria-pressed"), "true");
  assert.equal(await button("Sectors").getAttribute("aria-pressed"), "true");
  assert.equal(reads.length, 3);
  await button("Nederlands").click();
  await page.route("**/v1/missions", route => route.fulfill({ json: { accountId: owner, missions: [] } }));
  await button("Missions vernieuwen").click();
  await page.getByText("Nog geen opgeslagen Missions.").waitFor();
  await page.route("**/v1/missions", route => route.fulfill({ status: 403 }));
  await button("Missions vernieuwen").click();
  assert.equal(await page.getByRole("alert").innerText(), "Kan de Missions niet laden.");
  await button("English").click();
  assert.equal(await page.getByRole("alert").innerText(), "Could not load Missions.");
});

test("Dutch devices, pairing instructions and account actions", async (t) => {
  const { page, button, replies } = await staging(t, true, { locale: "nl" });
  assert.ok(await button("Apparaten").isVisible());
  await button("Passkey toevoegen").click();
  assert.ok(await page.getByLabel("Huidig wachtwoord").isVisible());
  await button("Annuleren").click();
  await button("Apparaten").click();
  await page.getByRole("region", { name: "Mijn apparaten" }).getByText("Geen gekoppelde apparaten.").waitFor();
  await button("Apparaat koppelen").click();
  await page.getByLabel("Koppelcode").fill("123");
  await button("Code controleren").click();
  assert.equal(await page.getByRole("alert").innerText(), "Voer precies acht cijfers in.");
  const data = invitation();
  replies.push({ json: data }, { json: { state: "approved", comparison, expiresAt: data.expiresAt } });
  await page.getByLabel("Koppelcode").fill(code);
  await button("Code controleren").click();
  await button("Apparaat goedkeuren").click();
  await page.getByText(comparison).waitFor();
  assert.match(await page.getByRole("dialog").innerText(), /Vergelijk alle zes cijfers/);
  replies.push({ status: 204 }, { status: 503 });
  await button("Annuleren").click();
  await button("Uitloggen").click();
  assert.match(await page.getByRole("alert").innerText(), /Uitloggen is niet gelukt/);
  await button("English").click();
  assert.equal(await page.getByRole("alert").innerText(), "Could not log out. Try again.");
});

// Synthetic same-origin API fixtures, not a live staging integration.
async function staging(t, session = false, { policy, locale = "en-US", ownerIndex } = {}) {
  const browser = await chromium.launch({
    args: chrome.args,
    executablePath: await chrome.executablePath(),
  });
  t.after(() => browser.close());
  const page = await browser.newPage({ locale, viewport: { width: 360, height: 720 } });
  page.setDefaultTimeout(2500);
  const origin = "https://jetpack.test";
  const posts = [];
  const replies = [];
  const inventory = { requests: [], reply: { json: { devices: [] } } };
  const reads = [], external = [];
  await page.route("**/*", (route) => {
    const request = route.request();
    const url = new URL(request.url());
    if (url.origin !== origin) { external.push(url.origin); return route.abort(); }
    if (url.pathname === "/")
      return route.fulfill({
        path: new URL("../dist/index.html", import.meta.url).pathname,
        headers: policy ? { "Content-Security-Policy": policy } : {},
      });
    if (url.pathname === "/v1/me" && request.method() === "GET") {
      return route.fulfill(
        session
          ? { status: 200, json: { id: owner } }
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
    if (url.pathname.startsWith("/v1/missions")) {
      const headers = request.headers();
      reads.push([request.method(), url.pathname + url.search, headers["x-jetpack-csrf"],
        headers["x-jetpack-account"], headers.authorization]);
      return saved(route, ownerIndex);
    }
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
  return { page, button, posts, replies, inventory, reads, external };
}
const post = (action, body) => [
  "POST",
  `/v1/auth/${action}`,
  "1",
  "application/json",
  body,
];

test("restore a staging session and retry failed logout", async (t) => {
  const { page, button, posts, replies } = await staging(t, true);
  await page.getByText("Signed in", { exact: true }).waitFor();
  assert.equal(await page.locator("polyline").count(), 2);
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
    await button(firstLabel).click();
    await button("Devices").click();
    await button("Pair device").click();
    await page.route("**/v1/me", (route) => route.fulfill({ status: 401 }));
    await page.evaluate((event) => {
      (event === "focus" ? window : document).dispatchEvent(new Event(event));
    }, event);
    await button("Sign in").waitFor();
    assert.equal(await page.locator(".field, aside, polyline, dialog[open]").count(), 0);
    assert.doesNotMatch(await page.innerText("body"), /1970-01-02|Signed in|Explorer 01/);
  });
}

for (const event of ["focus", "visibilitychange"]) {
  test(`account identity replacement on ${event} clears private state before loading the new account`, async (t) => {
    const { page, button, replies } = await staging(t, true);
    await button(firstLabel).click();
    await button("Sectors").click();
    await button("Devices").click();
    await lookup({ page, button, replies }, invitation());
    await button("Cancel").click();
    await button("Add passkey").click();
    await page.getByLabel("Current password").fill(credentials.password);
    let universe;
    await page.route("**/v1/missions", (route) => { universe = route; });
    await page.route("**/v1/me", (route) => route.fulfill({ json: { id: other } }));
    await page.evaluate((event) => {
      (event === "focus" ? window : document).dispatchEvent(new Event(event));
    }, event);
    await page.getByText("Loading Missions…").waitFor();
    assert.equal(await page.locator(".field, aside section, aside .row, polyline, dialog[open], input[type=password]").count(), 0);
    assert.ok(await button("Devices").isVisible());
    assert.doesNotMatch(await page.innerText("body"), /1970-01-02|Explorer 01|Passkey added/);
    assert.ok(universe, "replacement identity must request its own Universe");
    await saved(universe);
    await page.locator(".field").waitFor();
    assert.equal(await button("Sparks").getAttribute("aria-pressed"), "true");
    assert.ok(await button(replacementLabel).isVisible());
    await button("Devices").click();
    await page.getByText("No paired devices.", { exact: true }).waitFor();
    assert.equal(await page.locator("aside bdi").filter({ hasText: /^Explorer 01$/ }).count(), 0);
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
    await button(firstLabel).click();
    await page.route("**/v1/me", (route) => route.fulfill({ json: { id: other } }));
    await page.evaluate(() => window.dispatchEvent(new Event("focus")));
    await button(replacementLabel).waitFor();
    assert.equal(await button(firstLabel).count(), 0);
  });
}

test("explicit logout clears Mission selection, pairing and filters before signing back in", async (t) => {
  const fixture = await staging(t, true);
  const { page, button, replies } = fixture;
  await button(firstLabel).click();
  await button("Devices").click();
  await lookup({ page, button, replies }, invitation());
  await button("Cancel").click();
  await button("Sectors").click();
  replies.push({ status: 204 }, { status: 204 });
  await button("Log out").click();
  await button("Sign in").waitFor();
  assert.equal(await page.locator("aside, .field, polyline").count(), 0);
  assert.doesNotMatch(await page.innerText("body"), /1970-01-02|Explorer 01/);
  await openLogin(fixture);
  await button("Sign in").click();
  await page.locator(".field").waitFor();
  assert.equal(await button("Sparks").getAttribute("aria-pressed"), "true");
  assert.ok(await button(firstLabel).isVisible());
  await button("Devices").click();
  await page.getByText("No paired devices.", { exact: true }).waitFor();
  assert.equal(await page.locator("aside bdi").filter({ hasText: /^Explorer 01$/ }).count(), 0);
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
    return route.fulfill({ json: { id: owner } });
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

for (const path of ["/v1/missions", `/v1/missions/${first}`]) {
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
  await page.route("**/v1/missions", (route) => {
    if (++requests === 1) return saved(route);
    releaseNew = route;
  });
  // Hold only the first response so a cancelled response can still finish late.
  await holdResponse(page, "/v1/missions");
  replies.push({ status: 204 });
  await openLogin(fixture);
  await button("Sign in").click();
  await page.waitForFunction(() => window.__release);
  await page.route("**/v1/me", (route) => route.fulfill({ json: { id: other } }));
  await page.evaluate(() => window.dispatchEvent(new Event("focus")));
  await page.getByText("Loading Missions…").waitFor();
  const cancelled = await releaseResponse(page);
  assert.equal(cancelled, true, "identity replacement aborts the old Universe request");
  assert.equal(await button(firstLabel).count(), 0);
  assert.equal(await page.locator(".field").count(), 0);
  assert.ok(releaseNew);
  await saved(releaseNew);
  await button(replacementLabel).waitFor();
  assert.equal(await button(firstLabel).count(), 0);
});

test("account identity replacement cancels pending passkey registration verification", async (t) => {
  const { page, button, replies, creationOptions } = await register(t);
  await holdResponse(page, "/v1/auth/passkey/register/verify");
  replies.push({ json: { options: creationOptions, challengeId: "replacement" } }, { status: 204 });
  await button("Add passkey").click();
  await page.getByLabel("Current password").fill(credentials.password);
  await button("Continue").click();
  await page.waitForFunction(() => window.__release);
  await page.route("**/v1/me", (route) => route.fulfill({ json: { id: other } }));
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
test("login retries rejected credentials and keeps the map open", async (t) => {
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
  assert.equal(await page.locator("polyline").count(), 2);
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
          .filter((e) => /missions|universe.json|openstreetmap/.test(e.name)).length,
    ),
    0,
  );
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
        return route.fulfill(expired ? { status: 401 } : { json: { id: owner } });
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

test("rejected assertion never reloads private map", async (t) => {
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
  assert.ok(!requests.some((url) => /missions|universe.json|openstreetmap/.test(url)));
});

const id = Buffer.alloc(16, 1).toString("base64");
const fingerprint = Buffer.alloc(32, 2).toString("base64");
const owned = { deviceId: "fixture-device", fingerprint, name: "My explorer", model: "Lite" };
const inventoryRequest = (account = owner) => ["GET", "", "1", account, undefined];

test("Devices shows account controls without demo filters", async (t) => {
  const { page, button } = await staging(t, true);
  await button("Devices").click();
  await page.getByRole("region", { name: "Account devices" }).getByText("No paired devices.").waitFor();
  assert.ok(await button("Pair device").isVisible());
  assert.doesNotMatch(await page.innerText("body"), /demo|Canal loop|Remove Mission/i);
});

test("account inventory is separate from Mission filters and fails closed", async (t) => {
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
  await page.route("**/v1/me", (route) => route.fulfill({ json: { id: other } }));
  await page.evaluate(() => window.dispatchEvent(new Event("focus")));
  await button(replacementLabel).waitFor();
  inventory.reply = { json: { devices: [] } };
  await button("Devices").click();
  await page.getByText("No paired devices.").waitFor();
  assert.ok(await releaseResponse(page));
  assert.deepEqual(inventory.requests, [inventoryRequest(), inventoryRequest(other)]);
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
    await page.route("**/v1/me", (route) => route.fulfill({ json: { id: other } }));
    await releaseResponse(page);
    await page.waitForFunction(() => /1970-01-01|My explorer|Device paired/.test(document.body.innerText));
    assert.doesNotMatch(await page.innerText("body"), /My explorer|Device paired/);
    await button(replacementLabel).waitFor();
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
      await page.route("**/v1/me", (route) => route.fulfill({ json: { id: other } }));
      await page.evaluate(() => window.dispatchEvent(new Event("focus")));
      await button(replacementLabel).waitFor();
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
      owner,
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
    owner,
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
    route.fulfill({ json: { id: other } }),
  );
  let pending, universe;
  await page.route("**/v1/me", (route) => { pending = route; }, { times: 1 });
  await page.route("**/v1/missions", (route) => { universe = route; });
  const verification = page.waitForRequest("**/v1/me");
  await button("Check code").click();
  await verification;
  await holdResponse(page, "/v1/me");
  await page.evaluate(() => window.dispatchEvent(new Event("focus")));
  await page.waitForFunction(() => window.__release !== undefined);
  // A queued cancellation can still arrive after the dialog is masked.
  await page.locator("aside dialog[open]").dispatchEvent("cancel");
  await pending.fulfill({ json: { id: owner } }).catch(() => {});
  await releaseResponse(page);
  await page.locator(".field").waitFor({ state: "detached" });
  assert.equal(await page.locator(".field, aside section, aside .row, polyline, dialog[open]").count(), 0,
    "cancelling lookup must not leave the previous account's map visible");
  assert.deepEqual(posts, []);
  await saved(universe);
  await button(replacementLabel).waitFor();
});

test("P4 never sends approval for a replacement account", async (t) => {
  const fixture = await staging(t, true);
  const { page, button, posts } = fixture;
  await button("Devices").click();
  await lookup(fixture, invitation());
  await page.route("**/v1/me", (route) =>
    route.fulfill({ json: { id: other } }),
  );
  await button("Approve device").click();
  await button(replacementLabel).waitFor();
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
