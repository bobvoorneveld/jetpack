export type Point = [number, number];
export type Mission = { name: string; device: string; track: Point[] };
// Local axial units, not geographic coordinates. Sample synthetic grid-aligned legs.
export function project([q, r]: Point, scale: number): Point {
  return [400 + scale * (q + r / 2), 260 + (scale * r * Math.sqrt(3)) / 2];
}
const directions: Point[] = [
  [0, 1],
  [1, 0],
  [1, -1],
  [0, -1],
  [-1, 0],
  [-1, 1],
];
const key = ([q, r]: Point) => `${q},${r}`;
const neighbors = ([q, r]: Point): Point[] =>
  directions.map(([a, b]) => [q + a, r + b]);
function largest(visited: Map<string, Point>, width: number) {
  const left = new Map(
    [...visited].filter(([, p]) =>
      neighbors(p).every((n) => visited.has(key(n))),
    ),
  );
  let best: Point[] = [];
  for (const [id, p] of left) {
    const group = [p];
    left.delete(id);
    for (const node of group)
      for (const n of neighbors(node)) if (left.delete(key(n))) group.push(n);
    if (group.length > best.length) best = group;
  }
  const outline: string[] = [];
  if (best.length) {
    const inside = new Set(best.map(key));
    const qs = best.map((p) => p[0]),
      rs = best.map((p) => p[1]);
    const lo = Math.min(...qs) - 1,
      hi = Math.max(...qs) + 1,
      bottom = Math.min(...rs) - 1,
      top = Math.max(...rs) + 1;
    const queue: Point[] = [[lo, bottom]],
      outside = new Set(queue.map(key));
    for (const p of queue)
      for (const n of neighbors(p)) {
        const [q, r] = n,
          id = key(n);
        if (
          q < lo ||
          q > hi ||
          r < bottom ||
          r > top ||
          inside.has(id) ||
          outside.has(id)
        )
          continue;
        outside.add(id);
        queue.push(n);
      }
    for (const p of best) {
      const [x, y] = project(p, width);
      const vertex = (i: number) =>
        `${x + (width * Math.sin((i * Math.PI) / 3)) / Math.sqrt(3)},${y + (width * Math.cos((i * Math.PI) / 3)) / Math.sqrt(3)}`;
      neighbors(p).forEach((n, i) => {
        if (outside.has(key(n))) outline.push(`M${vertex(i)}L${vertex(i + 1)}`);
      });
    }
  }
  return { clusterSize: best.length, outline };
}
export function grid(routes: Mission[], large: boolean) {
  const width = (256 * 2 ** (large ? 13 : 14)) / (15247 * (large ? 1 : 8)),
    stride = large ? 8 : 1;
  const paths = routes.map((m) =>
    m.track.map((p) => project(p, width / stride)),
  );
  const hits = new Map<string, Point>();
  for (const { track } of routes)
    track.forEach(([q, r], i) => {
      const [a, b] = track[Math.max(0, i - 1)]!;
      const steps = Math.max(
        1,
        Math.ceil(Math.max(Math.abs(q - a), Math.abs(r - b)) / stride),
      );
      for (let j = 0; j <= steps; j++) {
        const Q = Math.round((a + ((q - a) * j) / steps) / stride),
          R = Math.round((b + ((r - b) * j) / steps) / stride);
        for (let u = Q - 1; u <= Q + 1; u++)
          for (let v = R - 1; v <= R + 1; v++) {
            const p: Point = [u, v];
            if (hits.has(key(p))) continue;
            let low = 0,
              high = 1;
            // Clip the segment against the three pairs of parallel hex sides.
            for (const [x, y] of [
              [2, 1],
              [1, 2],
              [1, -1],
            ] as Point[]) {
              const start = x * (a - u * stride) + y * (b - v * stride),
                delta = x * (q - a) + y * (r - b);
              if (!delta) {
                if (Math.abs(start) > stride) high = -1;
                continue;
              }
              const h = (-stride - start) / delta,
                k = (stride - start) / delta;
              low = Math.max(low, Math.min(h, k));
              high = Math.min(high, Math.max(h, k));
            }
            if (low <= high + 1e-10) hits.set(key(p), p);
          }
      }
    });
  const cells = [];
  for (let r = -9; r <= 9; r++)
    for (let q = -16; q <= 16; q++) {
      const [x, y] = project([q, r], width);
      if (x < -width || x > 800 + width || y < -width || y > 520 + width)
        continue;
      const visited = hits.has(key([q, r]));
      const points = Array.from({ length: 6 }, (_, i) => {
        const a = (i * Math.PI) / 3;
        return [
          x + (Math.sin(a) * width) / Math.sqrt(3),
          y + (Math.cos(a) * width) / Math.sqrt(3),
        ];
      }).join(" ");
      cells.push({ points, visited });
    }
  return { cells, paths, count: hits.size, ...largest(hits, width) };
}
// EPSG:3857, the same Martinitoren datum as the native app.
export function basemap(large: boolean) {
  const z = large ? 13 : 14,
    world = 256 * 2 ** z,
    lat = (53.21938073 * Math.PI) / 180;
  const left = world * (0.5 + 6.56821468 / 360) - 400;
  const top = (world * (1 - Math.asinh(Math.tan(lat)) / Math.PI)) / 2 - 260;
  const tiles = [];
  for (let x = Math.floor(left / 256); x * 256 < left + 800; x++)
    for (let y = Math.floor(top / 256); y * 256 < top + 520; y++)
      tiles.push({
        x: x * 256 - left,
        y: y * 256 - top,
        url: `https://tile.openstreetmap.org/${z}/${x}/${y}.png`,
      });
  return { tiles, bar: (500 * world) / (40075016.686 * Math.cos(lat)) };
}
