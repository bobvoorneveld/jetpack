<script setup lang="ts">
import { onBeforeUnmount, ref } from "vue";
import { fields, invitation, label } from "./pairing";
const props = defineProps<{
  verify: (signal: AbortSignal) => Promise<AbortSignal>;
  invalidate: () => void;
}>();
const popup = ref<HTMLDialogElement>();
const code = ref("");
const message = ref("");
const comparison = ref("");
const device = ref<Awaited<ReturnType<typeof invitation>>>();
const step = ref<
  | "entry"
  | "lookup"
  | "review"
  | "approving"
  | "waiting"
  | "confirmed"
  | "finishing"
  | "cancelling"
  | "paired"
  | "error"
>("entry");
let attempt = new AbortController();
let poll: number, expiry: number;
function clear() {
  attempt.abort();
  clearTimeout(poll);
  clearTimeout(expiry);
  device.value = undefined;
  message.value = comparison.value = code.value = "";
}
onBeforeUnmount(clear);
function start() {
  clear();
  attempt = new AbortController();
  step.value = "entry";
  popup.value?.showModal();
}
function fail(reason: string) {
  clear();
  step.value = "error";
  message.value = reason;
}
function timeout() {
  fail(
    step.value === "finishing"
      ? uncertain
      : "Pairing timed out. Start again with a fresh code.",
  );
}
const uncertain =
  "Pairing could not be verified. Check your account’s devices before trying again.";
function check(signal: AbortSignal) {
  signal.throwIfAborted();
  if (device.value && Date.now() >= device.value.expiresAt * 1000) {
    timeout();
    throw Error();
  }
}
async function request(
  path: string,
  body: Record<string, string>,
  status: number,
  accept: (response: Response) => Promise<() => void>,
) {
  const local = attempt.signal;
  const deadline = window.setTimeout(() => {
    if (!local.aborted) failure();
  }, 15000);
  try {
    const account = await props.verify(local);
    const signal = AbortSignal.any([local, account]);
    check(signal);
    const response = await fetch(`/v1/${path}`, {
      method: "POST",
      signal,
      mode: "same-origin",
      credentials: "same-origin",
      cache: "no-store",
      redirect: "error",
      headers: { "Content-Type": "application/json", "X-Jetpack-CSRF": "1" },
      body: JSON.stringify(body),
    });
    check(signal);
    if (response.status === 401) {
      props.invalidate();
      return;
    }
    if (response.status === 410) {
      timeout();
      return;
    }
    if (response.status !== status) throw Error();
    const apply = await accept(response);
    check(signal);
    await props.verify(local);
    check(signal);
    apply();
  } catch {
    if (!local.aborted) failure();
  } finally {
    clearTimeout(deadline);
  }
}
function failure() {
  fail(
    step.value === "finishing"
      ? uncertain
      : step.value === "cancelling"
        ? "Cancellation not verified. Reject on your device."
        : "Could not verify pairing. Reject any prompt and start again.",
  );
}
function lookup() {
  if (step.value !== "entry") return;
  if (!/^[0-9]{8}$/.test(code.value)) {
    message.value = "Enter exactly eight digits.";
    return;
  }
  step.value = "lookup";
  message.value = "";
  const body = { code: code.value };
  code.value = "";
  void request("pairings/lookup", body, 200, async (response) => {
    const result = await invitation(response);
    return () => {
      const remaining = result.expiresAt * 1000 - Date.now();
      if (remaining <= 0) return timeout();
      expiry = window.setTimeout(timeout, remaining);
      device.value = result;
      step.value = "review";
    };
  });
}
function progress(approve: boolean) {
  if (step.value !== (approve ? "review" : "waiting") || !device.value) return;
  const { id, fingerprint, expiresAt } = device.value;
  if (approve) step.value = "approving";
  void request(
    approve ? "pairings/approve" : "pairings/status",
    approve ? { id, fingerprint } : { id },
    200,
    async (response) => {
      const data = await fields(response, ["state", "expiresAt"], true);
      if (data.expiresAt !== expiresAt) throw Error();
      if (!approve && data.state === "expired") return timeout;
      if (!approve && data.state === "confirmed")
        return () => {
          step.value = "confirmed";
          message.value = comparison.value = "";
        };
      const digits = data.comparison;
      if (
        data.state !== "approved" ||
        typeof digits !== "string" ||
        !/^[0-9]{6}$/.test(digits) ||
        (!approve && digits !== comparison.value)
      )
        throw Error();
      return () => {
        comparison.value = digits;
        step.value = "waiting";
        if (!approve)
          message.value = "Still waiting for physical confirmation.";
        poll = window.setTimeout(() => progress(false), 5000);
      };
    },
  );
}
function finish() {
  if (step.value !== "confirmed" || !device.value) return;
  const { id, fingerprint } = device.value;
  step.value = "finishing";
  void request("devices/pair", { id }, 201, async (response) => {
    const result = await fields(response, ["deviceId", "fingerprint"]);
    label(result.deviceId);
    if (result.fingerprint !== fingerprint) throw Error();
    return () => {
      clear();
      step.value = "paired";
    };
  });
}
function cancel() {
  if (["approving", "cancelling", "finishing"].includes(step.value)) return;
  if (device.value && ["waiting", "confirmed"].includes(step.value)) {
    attempt.abort();
    clearTimeout(poll);
    attempt = new AbortController();
    step.value = "cancelling";
    comparison.value = message.value = "";
    void request(
      "pairings/cancel",
      { id: device.value.id },
      204,
      async () => close,
    );
  } else close();
}
function close() {
  clear();
  popup.value?.close();
}
</script>
<template>
  <button class="pair" @click="start">Pair device</button>
  <dialog ref="popup" aria-labelledby="pairTitle" @cancel.prevent="cancel">
    <small>JETPACK / ACCOUNT PAIRING</small>
    <h2 id="pairTitle">
      {{ step === "paired" ? "Device paired" : "Link your Jetpack" }}
    </h2>
    <form v-if="step === 'entry'" @submit.prevent="lookup">
      <p>Enter the eight-digit code shown on your Jetpack.</p>
      <input
        aria-label="Pairing code"
        v-model="code"
        inputmode="numeric"
        autocomplete="off"
      />
      <button class="pair">Check code</button>
    </form>
    <template v-if="device">
      <p>
        Name: <bdi>{{ device.name }}</bdi><br />Model:
        <bdi>{{ device.model }}</bdi>
      </p>
      <p>
        Fingerprint: <code>{{ device.fingerprint }}</code>
      </p>
    </template>
    <template v-if="step === 'review'">
      <p>Approve only if these details match your device.</p>
      <button class="pair" @click="progress(true)">
        Approve device
      </button></template
    >
    <template v-if="step === 'waiting'">
      <div class="watch">{{ comparison }}</div>
      <p>
        Compare all six digits on both screens. Press the physical button on
        your Jetpack only if they match. Otherwise reject on the device and
        cancel here.
      </p>
    </template>
    <template v-if="step === 'confirmed'"
      ><p>Device confirmed. Finish to link it to your account.</p>
      <button class="pair" @click="finish">Finish pairing</button></template
    >
    <p v-if="step === 'paired'">Enrollment verified. Sync has not started.</p>
    <p v-if="message" :role="step === 'waiting' ? 'status' : 'alert'">
      {{ message }}
    </p>
    <p
      v-if="['lookup', 'approving', 'finishing', 'cancelling'].includes(step)"
      role="status"
    >
      Waiting for the server…
    </p>
    <button
      @click="cancel"
      :disabled="['approving', 'finishing', 'cancelling'].includes(step)"
    >
      {{ ["paired", "error"].includes(step) ? "Close" : "Cancel" }}
    </button>
  </dialog>
</template>
<style scoped>
dialog {
  overflow-wrap: anywhere;
}
</style>
