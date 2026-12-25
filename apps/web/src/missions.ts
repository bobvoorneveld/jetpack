import type { Mission, Point } from "./grid";

// The current API supplies local axial synthetic tracks, not GPS coordinates.
// Never let an untyped response reach grid() or the Mission/device controls.
export function parseMissions(value: unknown): Mission[] {
  if (!Array.isArray(value) || value.length > 1000) throw new Error("Invalid Missions");
  // Bound both grid's segment sampler and largest()'s rectangular flood fill.
  // These are prototype rendering budgets, not geographic/account limits.
  let samples = 0;
  let minQ = Infinity, maxQ = -Infinity, minR = Infinity, maxR = -Infinity;
  return value.map((mission: unknown) => {
    if (!mission || typeof mission !== "object" ||
        !("name" in mission) || typeof mission.name !== "string" ||
        !("device" in mission) || typeof mission.device !== "string" ||
        !("track" in mission) || !Array.isArray(mission.track) || mission.track.length > 5000) {
      throw new Error("Invalid Mission");
    }
    let previous: Point | undefined;
    const track = mission.track.map((point: unknown): Point => {
      if (!Array.isArray(point) || point.length !== 2 ||
          !point.every((coordinate) => typeof coordinate === "number" && Number.isFinite(coordinate) && Math.abs(coordinate) <= 1_000_000)) {
        throw new Error("Invalid track point");
      }
      const current: Point = [point[0], point[1]];
      const [q, r] = current;
      const [a, b] = previous ?? current;
      samples += Math.max(1, Math.ceil(Math.max(Math.abs(q - a), Math.abs(r - b)))) + 1;
      minQ = Math.min(minQ, q);
      maxQ = Math.max(maxQ, q);
      minR = Math.min(minR, r);
      maxR = Math.max(maxR, r);
      // Include rounding, candidate neighbors and the flood-fill border.
      const area = (Math.ceil(maxQ) - Math.floor(minQ) + 5) *
        (Math.ceil(maxR) - Math.floor(minR) + 5);
      if (samples > 10_000 || area > 65_536) throw new Error("Invalid track extent");
      previous = current;
      return current;
    });
    return { name: mission.name, device: mission.device, track };
  });
}
