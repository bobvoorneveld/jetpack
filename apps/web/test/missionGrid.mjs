import test from "node:test";
import assert from "node:assert/strict";
import { missionGrid } from "../src/missionGrid.ts";

// Synthetic points in projected cell-width units relative to the JetGrid origin.
const origin = [6.56821468, 53.21938073];
const layers = ["sparks", "sectors"];
function point(layer, x, y = 0) {
  const degrees = 360 / (15247 * (layer === "sparks" ? 8 : 1));
  const north = Math.asinh(Math.tan((origin[1] * Math.PI) / 180));
  return [
    origin[0] + x * degrees,
    (Math.atan(Math.sinh(north - (y * degrees * Math.PI) / 180)) * 180) /
      Math.PI,
  ];
}
const ids = (segments, layer) =>
  missionGrid(segments, layer)
    .cells.map((c) => c.id)
    .sort();

test("isolated fixes match iOS GridTests reference cells without bridging Missions", () => {
  const fixes = [
    [origin],
    [],
    [[-0.375, 39.4753]],
    [[20.301, 67.849]],
    [origin],
  ];
  assert.deepEqual(ids(fixes, "sparks"), ["-6278,7851", "0,0", "10590,-11874"]);
  assert.deepEqual(ids(fixes, "sectors"), ["-785,981", "0,0", "1324,-1484"]);
});
test("closed rings round-trip to all three cells at the iOS reference corner", () => {
  for (const layer of layers) {
    const [{ ring }] = missionGrid([[origin]], layer).cells;
    assert.equal(ring?.length, 7);
    assert.deepEqual(ring[0], ring[6]);
    const corner = point(layer, 0.5, 1 / Math.sqrt(12));
    assert.ok(corner.every((value, i) => Math.abs(value - ring[0][i]) < 1e-11));
    assert.deepEqual(ids([[ring[0]]], layer), ["0,0", "0,1", "1,0"]);
    for (const vertex of ring) assert.equal(ids([[vertex]], layer).length, 3);
  }
});
test("invalid coordinates fail before projection; poles clamp at Mercator limits", () => {
  for (const fix of [[181, 0], [0, -91], [NaN, 0], [0]])
    assert.throws(() => missionGrid([[fix]], "sparks"), RangeError);
  for (const sign of [-1, 1]) {
    const cells = missionGrid([[[180, sign * 90]]], "sparks").cells;
    assert.equal(cells.length, 1);
    assert.ok(cells[0].ring.flat().every(Number.isFinite));
    assert.deepEqual(ids([[[180, sign * 85.05112878]]], "sparks"), [
      cells[0].id,
    ]);
  }
});
test("continuous clipping counts crossed cells, shared edges and corner grazes, not pauses", () => {
  for (const layer of layers) {
    const p = (x, y) => point(layer, x, y);
    const b = p(2);
    assert.deepEqual(ids([[origin, b]], layer), ["0,0", "1,0", "2,0"]);
    assert.deepEqual(ids([[origin, origin], [b]], layer), ["0,0", "2,0"]);
    assert.deepEqual(ids([[p(0.5, -0.2), p(0.5, 0.2)]], layer), ["0,0", "1,0"]);
    const y = 1 / Math.sqrt(12);
    const three = ["0,0", "0,1", "1,0"];
    assert.deepEqual(ids([[origin, p(0.5, y)]], layer), three);
    assert.deepEqual(ids([[p(0.13, y), p(0.91, y)]], layer), three);
    assert.deepEqual(ids([[p(0.13, y - 1e-6), p(0.91, y - 1e-6)]], layer), [
      "0,0",
      "1,0",
    ]);
  }
  const same = [[origin, point("sparks", 2)]];
  assert.deepEqual(ids(same, "sectors"), ["0,0"]);
});
test("only the largest edge-connected group of surrounded visited cells is core", () => {
  for (const layer of layers) {
    const flower = (q) =>
      [
        [0, 0],
        [1, 0],
        [1, -1],
        [0, -1],
        [-1, 0],
        [-1, 1],
        [0, 1],
      ].map(([x, r]) => [point(layer, q + x + r / 2, Math.sqrt(0.75) * r)]);
    const bridge = [[point(layer, 2), point(layer, 7)]];
    const result = missionGrid(
      [...flower(8), ...bridge, ...flower(0), ...flower(1)],
      layer,
    );
    assert.equal(result.coreSize, 2);
    assert.deepEqual(
      result.cells
        .filter((c) => c.core)
        .map((c) => c.id)
        .sort(),
      ["0,0", "1,0"],
    );
    assert.equal(missionGrid(flower(0).slice(1), layer).coreSize, 0);
    assert.equal(missionGrid(flower(0).slice(0, 6), layer).coreSize, 0);
  }
});
test("oversized maps and repeated work fail explicitly instead of returning partial coverage", () => {
  assert.throws(
    () =>
      missionGrid(
        [
          [
            [-179, -80],
            [179, 80],
          ],
        ],
        "sparks",
      ),
    RangeError,
  );
  const repeated = Array(3000).fill([origin, point("sectors", 1000)]);
  assert.throws(() => missionGrid(repeated, "sectors"), RangeError);
});
test("long diagonal through axial centers is complete in either direction", () => {
  for (const layer of layers) {
    const far = point(layer, -1000, 2000 * Math.sqrt(0.75));
    const expected = Array.from(
      { length: 2001 },
      (_, r) => `${-r},${r}`,
    ).sort();
    assert.deepEqual(ids([[origin, far]], layer), expected);
    assert.deepEqual(ids([[far, origin]], layer), expected);
  }
});
