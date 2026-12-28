<script setup lang="ts">
import { onBeforeUnmount, onMounted, ref } from "vue";
import { fields, inventory, invitation, label } from "./pairing";
type Binding = { signal: AbortSignal; id: string };
const props = defineProps<{
  binding: () => Binding;
  verify: (signal: AbortSignal) => Promise<Binding>;
  invalidate: () => void;
}>();
function userHeaders(account: Binding) {
  return { "X-Jetpack-CSRF": "1", "X-Jetpack-Account": account.id };
}
const devices = ref<Awaited<ReturnType<typeof inventory>>>();
const loading = ref(false);
let pending: AbortController | undefined;
async function refresh() {
  pending?.abort();
  const request = (pending = new AbortController());
  devices.value = undefined;
  loading.value = true;
  const deadline = window.setTimeout(() => request.abort(), 15000);
  try {
    const account = props.binding();
    const signal = AbortSignal.any([request.signal, account.signal]);
    signal.throwIfAborted();
    const response = await fetch("/v1/devices", {
      signal,
      mode: "same-origin",
      credentials: "same-origin",
      cache: "no-store",
      redirect: "error",
      headers: userHeaders(account),
    });
    signal.throwIfAborted();
    if (response.status === 401) return props.invalidate();
    if (response.status !== 200) return;
    const result = await inventory(response);
    signal.throwIfAborted();
    // The cookie may have changed since the server authorized this GET.
    await props.verify(signal);
    signal.throwIfAborted();
    devices.value = result;
    return result;
  } catch {
    // Never present a failed or incomplete list as an empty account.
    return;
  } finally {
    clearTimeout(deadline);
    if (pending === request) loading.value = false;
  }
}
onMounted(refresh);
onBeforeUnmount(() => pending?.abort());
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
  | "checking"
  | "cancelling"
  | "paired"
  | "error"
>("entry");
let attempt = new AbortController();
let poll: number, expiry: number;
let enrollmentSubmitted = false;
function clear() {
  attempt.abort();
  enrollmentSubmitted = false;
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
  if (enrollmentSubmitted) return void reconcile();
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
    const signal = AbortSignal.any([local, account.signal]);
    check(signal);
    if (path === "devices/pair") enrollmentSubmitted = true;
    const response = await fetch(`/v1/${path}`, {
      method: "POST",
      signal,
      mode: "same-origin",
      credentials: "same-origin",
      cache: "no-store",
      redirect: "error",
      headers: {
        "Content-Type": "application/json",
        ...userHeaders(account),
      },
      body: JSON.stringify(body),
    });
    // Discard stale responses first, but never let a wall-clock jump turn
    // an authoritative denial into an ambiguous timeout.
    signal.throwIfAborted();
    // Explicit denials are not lost receipts, even if this account already
    // owns a device with the same fingerprint.
    if ((response.status >= 400 && response.status < 500) || response.status === 503)
      enrollmentSubmitted = false;
    if (response.status === 401) {
      props.invalidate();
      return;
    }
    if (response.status === 410) {
      timeout();
      return;
    }
    if (response.status !== status) throw Error();
    check(signal);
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
  if (enrollmentSubmitted) return void reconcile();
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
    if (result.fingerprint !== fingerprint) {
      enrollmentSubmitted = false;
      throw Error();
    }
    return () => {
      clear();
      step.value = "paired";
      void refresh();
    };
  });
}
// End the invitation (including its timers) before reading committed state.
// A late POST continuation must never compete with this read or replay it.
async function reconcile() {
  const fingerprint = device.value?.fingerprint;
  clear();
  attempt = new AbortController();
  const { signal } = attempt;
  step.value = "checking";
  const list = await refresh();
  if (signal.aborted) return;
  if (list?.some((item) => item.fingerprint === fingerprint)) {
    step.value = "paired";
  } else fail(uncertain);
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
  <section aria-label="Account devices">
    <h3>Account devices</h3>
    <p v-if="loading" role="status">Checking devices…</p>
    <p v-else-if="!devices" role="alert">Could not load devices.</p>
    <p v-else-if="!devices.length">No paired devices.</p>
    <ul v-else>
      <li v-for="item in devices" :key="item.deviceId">
        <bdi>{{ item.name }}</bdi> · <bdi>{{ item.model }}</bdi><br />
        <code>{{ item.fingerprint }}</code>
      </li>
    </ul>
    <button :disabled="loading" @click="refresh">Refresh devices</button>
    <button class="pair" @click="start">Pair device</button>
  </section>
  <h3>Demo filters</h3>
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
    <p v-if="step === 'checking'" role="status">Checking account devices…</p>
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
      {{ ["paired", "checking", "error"].includes(step) ? "Close" : "Cancel" }}
    </button>
  </dialog>
</template>
<style scoped>
section, dialog {
  overflow-wrap: anywhere;
}
</style>
