import { payload } from "./pairing";

export type Mission = {
  id: string;
  label: string;
  duration: string;
  fixCount: number;
  segments: number[][][];
};

function uuid(value: unknown) {
  if (
    typeof value !== "string" ||
    !/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(value)
  )
    throw Error();
  return value.toLowerCase();
}
function natural(value: unknown) {
  if (typeof value !== "number" || !Number.isSafeInteger(value) || value < 0)
    throw Error();
  return value;
}

function startLabel(ms: unknown) {
  // JSON rounds Int64.max to 2 ** 63. All representable Dates are safe integers.
  if (typeof ms !== "number" || !Number.isInteger(ms) || ms < 0 || ms > 2 ** 63)
    throw Error();
  const date = new Date(ms);
  if (Number.isNaN(date.getTime())) return "Start time unavailable";
  return `${date.toISOString().split(".")[0].replace("T", " ")} UTC`;
}

export async function loadMissions(
  accountId: string,
  lifetime: AbortSignal,
  invalidate: () => void,
  pacing: { nextStart: number },
): Promise<Mission[]> {
  const owner = uuid(accountId);
  const budget = { remaining: 16 * 1024 * 1024 };
  const batch = new AbortController();
  const signal = AbortSignal.any([lifetime, batch.signal]);
  // One start queue for the index, details and retries. Leave headroom for
  // /me and Devices on the gateway's shared 20 requests/second allowance.
  let queue = Promise.resolve();
  async function slot() {
    signal.throwIfAborted();
    while (pacing.nextStart > performance.now()) {
      await new Promise<void>((resolve, reject) => {
        const timer = window.setTimeout(() => {
          signal.removeEventListener("abort", cancel);
          resolve();
        }, Math.ceil(pacing.nextStart - performance.now()));
        function cancel() {
          clearTimeout(timer);
          reject(signal.reason);
        }
        signal.addEventListener("abort", cancel, { once: true });
      });
      signal.throwIfAborted();
    }
    pacing.nextStart = performance.now() + 70;
  }
  async function get(suffix = "") {
    for (let attempt = 0; ; attempt++) {
      await (queue = queue.then(slot));
      let timer: number | undefined;
      const deadline = new Promise<never>((_, reject) => {
        timer = window.setTimeout(() => {
          batch.abort();
          reject(signal.reason);
        }, 15000);
      });
      try {
        const result = await Promise.race([read(suffix, attempt), deadline]);
        if (result) return result;
      } finally {
        clearTimeout(timer);
      }
    }
  }
  async function read(suffix: string, attempt: number) {
    signal.throwIfAborted();
    const response = await fetch(`/v1/missions${suffix}`, {
      signal,
      mode: "same-origin",
      credentials: "same-origin",
      redirect: "error",
      cache: "no-store",
      headers: { "X-Jetpack-CSRF": "1", "X-Jetpack-Account": accountId },
    });
    signal.throwIfAborted();
    if (response.status === 429 && attempt < 2) {
      void response.body?.cancel().catch(() => {});
      const hint = response.headers.get("Retry-After");
      const delay = !hint ? 0 : /^\d+$/.test(hint)
        ? Number(hint) * 1000 : Date.parse(hint) - Date.now();
      if (delay > 60000) throw Error();
      pacing.nextStart = Math.max(pacing.nextStart, performance.now() + Math.max(1000 * 2 ** attempt, delay || 0));
      return;
    }
    if (response.status === 401) invalidate();
    if (response.status !== 200) throw Error();
    const result = await payload(response, budget);
    signal.throwIfAborted();
    if (uuid(result.data.accountId) !== owner) throw Error();
    return result;
  }
  const { data, count } = await get();
  const entries: unknown = data.missions;
  if (!Array.isArray(entries) || count !== 2 + 4 * entries.length)
    throw Error();
  const seen = new Set<string>();
  const summaries = entries.map((entry, i) => {
    const id = uuid(entry.id);
    if (seen.has(id)) throw Error();
    seen.add(id);
    const seconds = Math.floor(natural(entry.durationMs) / 1000);
    return {
      id,
      label: `Mission ${i + 1} · ${startLabel(entry.startUtcMs)}`,
      duration: `${Math.floor(seconds / 60)}:${String(seconds % 60).padStart(2, "0")}`,
      fixCount: natural(entry.fixCount),
    };
  });
  const missions: Mission[] = [];
  async function detail(index: number) {
    const summary = summaries[index];
    const { data, count } = await get(`/${summary.id}`);
    const segments: unknown = data.segments;
    if (count !== 3 || uuid(data.id) !== summary.id || !Array.isArray(segments))
      throw Error();
    let fixes = 0;
    for (const segment of segments) {
      if (!Array.isArray(segment) || !segment.length) throw Error();
      for (const point of segment) {
        if (
          !Array.isArray(point) ||
          point.length !== 2 ||
          !point.every(Number.isFinite) ||
          Math.abs(point[0]) > 180 ||
          Math.abs(point[1]) > 90
        )
          throw Error();
        fixes++;
      }
    }
    if (fixes !== summary.fixCount) throw Error();
    missions[index] = { ...summary, segments };
  }
  let next = 0;
  async function worker() {
    while (next < summaries.length) await detail(next++);
  }
  try {
    await Promise.all(Array.from({ length: Math.min(4, summaries.length) }, worker));
    return missions;
  } finally {
    batch.abort();
  }
}
