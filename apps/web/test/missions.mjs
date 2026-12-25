import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { parseMissions } from "../src/missions.ts";
import { grid } from "../src/grid.ts";
const mission = (track) => ({ name: "synthetic", device: "fixture", track });

test("Mission adapter preserves supported synthetic samples, empty and fractional tracks", () => {
  const samples = JSON.parse(readFileSync(new URL("../private/universe.json", import.meta.url)));
  assert.deepEqual(parseMissions(samples), samples);
  assert.deepEqual(parseMissions([]), []);
  const supported = [mission([]), mission([[-0.5, 1.25], [2, -3]]), mission([[40, 0]])];
  assert.deepEqual(parseMissions(supported), supported);
  assert.ok(grid(parseMissions(supported), false).count > 0);
  // Coordinates need not lie inside the visible map; only computational work is bounded.
  assert.deepEqual(parseMissions([mission([[100000, 100000]])]), [mission([[100000, 100000]])]);
});
for (const [label, value] of [
  ["non-array response", {}],
  ["missing fields", [{ name: "synthetic-malformed" }]],
  ["non-finite coordinate", [mission([[Infinity, 0]])]],
  ["NaN coordinate", [mission([[NaN, 0]])]],
  ["string coordinate", [mission([["1", 0]])]],
  ["long tuple", [mission([[0, 0, 1]])]],
  ["unsafe coordinate magnitude", [mission([[1e100, 1e100]])]],
  ["excessive segment sampling", [mission([[0, 0], [20000, 0]])]],
  ["excessive total sampling", [mission(Array.from({ length: 2500 }, () => [0, 0])), mission(Array.from({ length: 2501 }, () => [0, 0]))]],
  ["excessive flood-fill area", [mission([[0, 0]]), mission([[300, 300]])]],
  ["excessive Mission count", Array.from({ length: 1001 }, () => mission([]))],
]) {
  test(`Mission adapter rejects ${label} before grid evaluation`, () => {
    assert.throws(() => parseMissions(value), /Invalid/);
  });
}

test("Mission adapter accepts exactly the aggregate sampling budget across valid tracks", () => {
  const tracks = [mission(Array.from({ length: 2500 }, () => [0, 0])), mission(Array.from({ length: 2500 }, () => [0, 0]))];
  assert.deepEqual(parseMissions(tracks), tracks);
});
