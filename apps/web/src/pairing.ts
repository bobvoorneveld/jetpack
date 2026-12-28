// Count property tokens before accepting JSON.parse's result: it silently
// overwrites duplicate (even escaped) keys. All accepted schemas are fixed.
async function payload(response: Response) {
  if (
    !/^application\/json(?:\s*;|$)/i.test(
      response.headers.get("content-type") ?? "",
    )
  )
    throw Error();
  const text = await response.text();
  const data = JSON.parse(text);
  return { data, count: text.match(/"(?:[^"\\]|\\.)*"\s*:/g)?.length };
}

export async function inventory(response: Response) {
  const { data, count } = await payload(response);
  const devices: unknown = data?.devices;
  if (!Array.isArray(devices) || count !== 1 + 4 * devices.length) throw Error();
  const ids = new Set<string>();
  const fingerprints = new Set<string>();
  return devices.map((entry) => {
    const deviceId = label(entry.deviceId);
    const fingerprint = binary(entry.fingerprint, 32);
    if (ids.has(deviceId) || fingerprints.has(fingerprint)) throw Error();
    ids.add(deviceId);
    fingerprints.add(fingerprint);
    return { deviceId, fingerprint, name: label(entry.name), model: label(entry.model) };
  });
}

export async function fields(
  response: Response,
  keys: string[],
  allowComparison = false,
) {
  const { data, count } = await payload(response);
  if (allowComparison && data?.state === "approved")
    keys = [...keys, "comparison"];
  if (
    !data ||
    typeof data !== "object" ||
    Array.isArray(data) ||
    Object.keys(data).length !== keys.length ||
    count !== keys.length ||
    !keys.every((key) => Object.hasOwn(data, key))
  )
    throw Error();
  return data as Record<string, unknown>;
}
function binary(value: unknown, length: number) {
  if (
    typeof value !== "string" ||
    atob(value).length !== length ||
    btoa(atob(value)) !== value
  )
    throw Error();
  return value;
}
export function label(value: unknown) {
  if (
    typeof value !== "string" ||
    !value.trim() ||
    /[\p{Cc}\p{Cf}]/u.test(value)
  )
    throw Error();
  return value;
}
export async function invitation(response: Response) {
  const { id, fingerprint, name, model, expiresAt } = await fields(response, [
    "id",
    "fingerprint",
    "name",
    "model",
    "expiresAt",
  ]);
  if (
    typeof expiresAt !== "number" ||
    !Number.isSafeInteger(expiresAt) ||
    expiresAt > Math.floor(Date.now() / 1000) + 300
  )
    throw Error();
  return {
    id: binary(id, 16),
    fingerprint: binary(fingerprint, 32),
    name: label(name),
    model: label(model),
    expiresAt,
  };
}
