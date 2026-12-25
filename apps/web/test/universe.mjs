import test from "node:test";
import assert from "node:assert/strict";
import { chromium } from "playwright-core";
import chrome from "@sparticuz/chromium";
test("add, filter, remove and undo recompute the full Universe core", async (t) => {
  const b = await chromium.launch({
    args: ["--disable-gpu"],
    executablePath: await chrome.executablePath(),
  });
  t.after(() => b.close());
  const p = await b.newPage({ viewport: { width: 390, height: 844 } });
  p.setDefaultTimeout(12000);
  await p.route("**/*", (r) => {
    let u = new URL(r.request().url());
    if (u.origin !== "https://jetpack.test") return r.abort();
    if (u.pathname === "/v1/me") return r.fulfill({ json: { id: "fixture" } });
    return r.fulfill({
      path: new URL(
        u.pathname === "/" ? "../dist/index.html" : "../private/universe.json",
        import.meta.url,
      ).pathname,
    });
  });
  await p.goto("https://jetpack.test");
  await p.locator(".field").waitFor();
  const click = (name) => p.getByRole("button", { name, exact: true }).click(),
    size = () => p.locator("[data-cluster]").getAttribute("data-cluster");
  assert.match(await p.innerText("footer"), /Largest cluster/);
  assert.equal(await size(), "0");
  await click("Sectors");
  assert.equal(await size(), "1");
  await click("Sparks");
  await click("Add demo Mission");
  const initial = Number(await size());
  assert.ok(initial > 1);
  assert.equal(await p.locator(".cluster").count(), 1);
  await click("Garden sweep");
  assert.equal(Number(await size()), initial);
  await click("Remove Mission");
  await click("Remove from demo");
  assert.equal(await size(), "0");
  assert.equal(await p.locator(".cluster").count(), 0);
  await click("Undo");
  assert.equal(Number(await size()), initial);
});