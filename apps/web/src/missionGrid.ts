// Geometry follows apps/ios/Core/JetGrid/Grid.swift. World y increases south.
type Point = [number, number];
const step = Math.sqrt(0.75);
const epsilon = 1e-14; // Grid.touched tolerance in normalized Mercator world units
const normals: Point[] = [
  [1, 0],
  [0.5, step],
  [-0.5, step],
];

function project([lon, lat]: number[]): Point {
  if (
    !Number.isFinite(lon) ||
    !Number.isFinite(lat) ||
    Math.abs(lon) > 180 ||
    Math.abs(lat) > 90
  )
    throw new RangeError("Invalid Mission coordinate");
  const phi =
    (Math.max(-85.05112878, Math.min(85.05112878, lat)) * Math.PI) / 180;
  return [(lon + 180) / 360, (1 - Math.asinh(Math.tan(phi)) / Math.PI) / 2];
}
const [ox, oy] = project([6.56821468, 53.21938073]);

function polygon([q, r]: Point, width: number): number[][] {
  // Integer vertex offsets give adjacent cells identical shared coordinates.
  const vertices = [
    [1, 1],
    [0, 2],
    [-1, 1],
    [-1, -1],
    [0, -2],
    [1, -1],
    [1, 1],
  ];
  return vertices.map(([i, j]) => {
    const x = ox + (width * (2 * q + r + i)) / 2;
    const y = oy + (width * step * (3 * r + j)) / 3;
    return [
      360 * x - 180,
      (Math.atan(Math.sinh(Math.PI * (1 - 2 * y))) * 180) / Math.PI,
    ];
  });
}

// Each pair of opposite half-planes bounds an interval of segment parameters.
// A single common t (even low === high) suffices for a touch.
function touches(x: number, y: number, dx: number, dy: number, width: number) {
  const limit = width / 2 + epsilon;
  let low = 0,
    high = 1;
  for (const [u, v] of normals) {
    const offset = x * u + y * v;
    const slope = dx * u + dy * v;
    if (Math.abs(slope) < 1e-15) {
      if (Math.abs(offset) > limit) return false;
    } else {
      const a = (-limit - offset) / slope;
      const b = (limit - offset) / slope;
      low = Math.max(low, Math.min(a, b));
      high = Math.min(high, Math.max(a, b));
      if (low > high) return false;
    }
  }
  return true;
}

const directions: Point[] = [
  [1, 0],
  [1, -1],
  [0, -1],
  [-1, 0],
  [-1, 1],
  [0, 1],
];

function largestCore(visited: Map<string, Point>) {
  const left = new Set<string>();
  for (const [id, [q, r]] of visited) {
    if (directions.every(([x, y]) => visited.has(`${q + x},${r + y}`)))
      left.add(id);
  }
  let best: string[] = [];
  for (const seed of left) {
    left.delete(seed);
    const group = [seed];
    for (const id of group) {
      const [q, r] = visited.get(id)!;
      for (const [x, y] of directions) {
        const neighbor = `${q + x},${r + y}`;
        if (left.delete(neighbor)) group.push(neighbor);
      }
    }
    // As in the demo, retain the first encountered component on equal sizes.
    if (group.length > best.length) best = group;
  }
  return new Set(best);
}

/** Independent Mercator coverage; longitudes do not wrap (Grid.swift).
 * Throws RangeError for invalid fixes or excessive work, never a partial map.
 */
export function missionGrid(
  segments: number[][][],
  layer: "sparks" | "sectors",
) {
  const width = 1 / (15247 * (layer === "sparks" ? 8 : 1));
  const height = width * step;
  const visited = new Map<string, Point>();

  let remaining = 2_000_000; // segments + candidate cells, including repeated trips
  function visit(a: Point, b: Point) {
    if (a[1] > b[1]) [a, b] = [b, a];
    const dx = b[0] - a[0],
      dy = b[1] - a[1];
    // Scan only the x span within one row spacing of each center line.
    // This exceeds the hex radius, and avoids a quadratic diagonal search.
    const first = Math.ceil((a[1] - oy) / height - 1);
    const last = Math.floor((b[1] - oy) / height + 1);
    for (let r = first; r <= last; r++) {
      const cy = oy + height * r;
      const t0 = dy ? Math.max(0, (cy - height - a[1]) / dy) : 0;
      const t1 = dy ? Math.min(1, (cy + height - a[1]) / dy) : 1;
      const q0 = (a[0] + dx * t0 - ox) / width - r / 2;
      const q1 = (a[0] + dx * t1 - ox) / width - r / 2;
      for (
        let q = Math.ceil(Math.min(q0, q1) - 1);
        q <= Math.max(q0, q1) + 1;
        q++
      ) {
        if (--remaining < 0)
          throw new RangeError("Mission grid work limit exceeded");
        const cx = ox + width * (q + r / 2);
        if (touches(a[0] - cx, a[1] - cy, dx, dy, width)) {
          visited.set(`${q},${r}`, [q, r]);
          if (visited.size > 50_000)
            throw new RangeError("Mission grid cell limit exceeded");
        }
      }
    }
  }

  for (const segment of segments) {
    if (--remaining < 0)
      throw new RangeError("Mission grid work limit exceeded");
    if (!segment.length) continue;
    let previous = project(segment[0]);
    if (segment.length === 1) visit(previous, previous);
    for (let i = 1; i < segment.length; i++) {
      const next = project(segment[i]);
      visit(previous, next);
      previous = next;
    }
  }
  const core = largestCore(visited);
  const cells = Array.from(visited, ([id, cell]) => ({
    id,
    ring: polygon(cell, width),
    core: core.has(id),
  }));
  return { cells, coreSize: core.size };
}
