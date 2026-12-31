import type { Mission } from "./missions";
import { missionGrid } from "./missionGrid";

type Grid = ReturnType<typeof missionGrid>;

// Cancel shared edges. A connected polyhex may have holes; the loop through
// its westernmost vertex is the exterior. Grid rings share exact vertices.
function exterior(cells: Grid["cells"]) {
  const edges = new Map<string, number[]>();
  for (const { core, ring } of cells) {
    if (!core) continue;
    for (let i = 1; i < ring.length; i++) {
      const a = ring[i - 1],
        b = ring[i];
      if (!edges.delete(`${b}:${a}`)) edges.set(`${a}:${b}`, a);
    }
  }
  if (!edges.size) return [];
  const next = new Map<string, number[]>();
  let west: number[] | undefined;
  for (const [edge, a] of edges) {
    next.set(edge.split(":")[1], a);
    if (!west || a[0] < west[0]) west = a;
  }
  const outline: number[][] = [];
  let point = west;
  while (point && next.has(String(point))) {
    outline.push(point);
    const key = String(point);
    point = next.get(key);
    next.delete(key);
  }
  return outline;
}

export function coverage(missions: Mission[], large: boolean) {
  try {
    const grid = missionGrid(
      missions.flatMap((m) => m.segments),
      large ? "sectors" : "sparks",
    );
    return { ...grid, outline: exterior(grid.cells) };
  } catch (error) {
    if (!(error instanceof RangeError)) throw error;
    return undefined;
  }
}

// North-up Web Mercator. Fit the data locally; no tile requests or geocoder.
function mercator([lon, lat]: number[]) {
  const rad = Math.PI / 180;
  return [lon * rad, -Math.asinh(Math.tan(lat * rad))];
}
export function projectMap(
  missions: Mission[],
  layer: ReturnType<typeof coverage>,
  selected: Mission | undefined,
  large: boolean,
) {
  if (!layer) return;
  const visible = selected ? coverage([selected], large) : layer;
  if (!visible) return;
  const segments = (selected ? [selected] : missions).flatMap(
    (m) => m.segments,
  );
  if (!segments.length) return null;
  let left = Infinity,
    right = -Infinity,
    top = Infinity,
    bottom = -Infinity;
  for (const { ring } of visible.cells)
    for (const point of ring) {
      const [x, y] = mercator(point);
      left = Math.min(left, x);
      right = Math.max(right, x);
      top = Math.min(top, y);
      bottom = Math.max(bottom, y);
    }
  const scale = Math.min(700 / (right - left), 400 / (bottom - top));
  const middleY = (top + bottom) / 2;
  function project(point: number[]) {
    const [x, y] = mercator(point);
    return [
      400 + (x - (left + right) / 2) * scale,
      260 + (y - middleY) * scale,
    ];
  }
  const metres = (140 * 6378137) / (scale * Math.cosh(middleY));
  return {
    scaleLabel:
      metres >= 1000
        ? `${(metres / 1000).toPrecision(2)} km`
        : `${Math.round(metres)} m`,
    lines: segments.map((segment) =>
      segment.map(([lon, lat]) =>
        project([lon, Math.max(-85.05112878, Math.min(85.05112878, lat))]),
      ),
    ),
    cells: visible.cells.map(({ id, ring }) => ({
      id,
      points: ring.map(project).join(" "),
    })),
    outline: layer.outline.map(project).join(" "),
    coreSize: layer.coreSize,
  };
}
