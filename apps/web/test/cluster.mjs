import test from "node:test";
import assert from "node:assert/strict";
import { grid } from "../src/grid.ts";
const ring = [
  [0, 0],
  [1, 0],
  [1, -1],
  [0, -1],
  [-1, 0],
  [-1, 1],
  [0, 1],
];
const cell = ([q, r]) => ({
  name: `${q}:${r}`,
  device: "fixture",
  track: [
    [q, r],
    [q, r],
  ],
});
test("largest surrounded core is global, excludes smaller islands and pending gaps", () => {
  const pair = ring.concat(ring.map(([q, r]) => [q + 1, r])).map(cell);
  const small = ring.map(([q, r]) => cell([q - 7, r]));
  assert.equal(grid(pair.concat(small), false).clusterSize, 2);
  assert.equal(grid(pair.concat(small), false).outline.length, 10);
  assert.equal(grid(ring.slice(1).map(cell), false).clusterSize, 0);
  assert.equal(
    grid(
      ring.map(([q, r]) => cell([q + 40, r])),
      false,
    ).clusterSize,
    1,
  );
  assert.equal(
    grid(
      ring.map(([q, r]) => cell([q * 8, r * 8])),
      true,
    ).clusterSize,
    1,
  );
});
