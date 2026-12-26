// P4 user responses are flat objects. Count property tokens before accepting
// JSON.parse's result: it silently overwrites duplicate (even escaped) keys.
export async function fields(
  response: Response,
  keys: string[],
  allowComparison = false,
) {
  if (
    !/^application\/json(?:\s*;|$)/i.test(
      response.headers.get("content-type") ?? "",
    )
  )
    throw Error();
  const text = await response.text();
  const data = JSON.parse(text);
  if (allowComparison && data?.state === "approved")
    keys = [...keys, "comparison"];
  if (
    !data ||
    typeof data !== "object" ||
    Array.isArray(data) ||
    Object.keys(data).length !== keys.length ||
    text.match(/"(?:[^"\\]|\\.)*"\s*:/g)?.length !== keys.length ||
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
