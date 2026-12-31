<script setup lang="ts">
import { computed, ref, shallowRef } from "vue";
import Account from "./Account.vue";
import Pairing from "./Pairing.vue";
import { loadMissions, type Mission } from "./missions";
import { coverage, projectMap } from "./projectMap";
const account = ref<InstanceType<typeof Account>>();
const state = ref<"guest" | "loading" | "ready" | "error">("guest");
const missions = shallowRef<Mission[]>([]);
const selected = shallowRef<Mission>();
const devices = ref(false);
const large = ref(false);
let active: AbortController | undefined;
// Only the start deadline survives a foreground restart, never the old queue.
let pacing = { nextStart: 0 };

function suspend() {
  active?.abort();
  active = undefined;
}
function verified() {
  if (state.value === "loading" && !active) void refresh();
}

function session(enabled: boolean) {
  suspend();
  pacing = { nextStart: 0 };
  devices.value = large.value = false;
  missions.value = [];
  selected.value = undefined;
  state.value = "guest";
  if (enabled) void refresh();
}
async function refresh() {
  const auth = account.value;
  if (!auth || active) return;
  const binding = auth.binding();
  const request = new AbortController();
  active = request;
  const signal = AbortSignal.any([binding.signal, request.signal]);
  state.value = "loading";
  selected.value = undefined;
  missions.value = [];
  const timer = window.setTimeout(() => request.abort(), 60000);
  // Release the snapshot even if a pending fetch ignores cancellation.
  const cancelled = new Promise<never>((_, reject) => {
    signal.addEventListener("abort", () => reject(signal.reason), { once: true });
  });
  try {
    const result = await Promise.race([
      loadMissions(binding.id, signal, auth.invalidate, pacing), cancelled,
    ]);
    signal.throwIfAborted();
    await Promise.race([auth.verify(signal), cancelled]);
    signal.throwIfAborted();
    missions.value = result;
    state.value = "ready";
  } catch {
    if (active === request && !binding.signal.aborted) state.value = "error";
  } finally {
    if (active === request) active = undefined;
    clearTimeout(timer);
    request.abort();
  }
}
const layer = computed(() => coverage(missions.value, large.value));
const map = computed(() =>
  projectMap(missions.value, layer.value, selected.value, large.value),
);
</script>
<template>
  <header>
    <svg width="32" height="32" viewBox="0 0 32 32">
      <path fill="#3aefff" d="M16 1L31 30 16 24 1 30Z" />
      <path fill="white" d="M16 1V24L1 30Z" /></svg
    ><strong>JETPACK</strong>
    <Account ref="account" @session="session" @suspend="suspend" @verified="verified" />
  </header>
  <div v-if="state === 'guest'" class="welcome">
    <strong>JETPACK</strong>
    <p>Sign in to explore your map.</p>
  </div>
  <main v-else>
    <div v-if="state === 'loading'" role="status" class="welcome">
      Loading Missions…
    </div>
    <section v-else>
      <div class="bar">
        <h1>Universe</h1>
        <nav v-if="missions.length" aria-label="Map layer">
          <button :aria-pressed="!large" @click="large = false">Sparks</button>
          <button :aria-pressed="large" @click="large = true">Sectors</button>
        </nav>
      </div>
      <div class="field" :class="{ large, selected: !!selected }">
        <p v-if="state === 'error'" role="alert">Could not load Missions.</p>
        <p v-else-if="!missions.length">No saved Missions yet.</p>
        <p v-else-if="map === undefined" role="alert">
          Map too large for this layer. Switch layers to try again.
        </p>
        <p v-else-if="!map">No recorded positions.</p>
        <svg
          v-else
          viewBox="0 0 800 520"
          role="img"
          :aria-label="selected?.label ?? 'All Mission routes'"
        >
          <polygon
            v-for="cell in map.cells"
            class="visited"
            :key="cell.id"
            :points="cell.points"
          />
          <path
            v-if="map.outline"
            class="cluster"
            :d="`M${map.outline}Z`"
            stroke="#ffe49b"
            stroke-width="4"
            fill="none"
          />
          <template v-for="(line, i) in map.lines" :key="i">
            <circle
              v-if="line.length === 1"
              class="singleton"
              :cx="line[0][0]"
              :cy="line[0][1]"
              r="6"
            />
            <polyline v-else :points="line.join(' ')" />
          </template>
          <text x="20" y="36" fill="white" font-size="24">↑ N</text>
          <text x="20" y="490" fill="white" font-size="24">
            ≈ {{ map.scaleLabel }}
          </text>
          <path
            d="M20 495v8h140v-8"
            stroke="white"
            fill="none"
            stroke-width="2"
          />
        </svg>
      </div>
      <footer v-if="missions.length">
        <b>{{ selected?.label ?? "All Missions" }}</b>
        <span v-if="map"
          >{{ map.cells.length }}
          {{ large ? "Sectors" : "Sparks" }} visited</span
        >
        <span v-if="map" aria-live="polite" :data-cluster="map.coreSize"
          >Galaxy · {{ map.coreSize }} (all Missions)</span
        >
      </footer>
    </section>
    <aside>
      <nav>
        <button :aria-pressed="!devices" @click="devices = false">
          Missions</button
        ><button :aria-pressed="devices" @click="devices = true">
          Devices
        </button>
      </nav>
      <Pairing
        v-if="devices && account"
        :binding="account.binding"
        :verify="account.verify"
        :invalidate="account.invalidate"
      />
      <template v-else>
        <button :disabled="state === 'loading'" @click="refresh">Refresh Missions</button>
        <button
          v-if="missions.length"
          class="row"
          :aria-pressed="!selected"
          @click="selected = undefined"
        >
          All Missions
        </button>
        <button
          v-for="m in missions"
          :key="m.id"
          class="row"
          :aria-label="m.label"
          :aria-pressed="selected === m"
          @click="selected = m"
        >
          <div>
            {{ m.label
            }}<small
              >{{ m.duration }} · {{ m.fixCount }}
              {{ m.fixCount === 1 ? "fix" : "fixes" }}</small
            >
          </div>
        </button>
        <p v-if="missions.length">
          Gold outlines the largest connected group of cells with all six
          neighbors visited, across all Missions.
        </p>
      </template>
    </aside>
  </main>
</template>
<style>
html[data-checking-owner] main,
html[data-checking-owner] dialog,
html[data-checking-owner] .account > :not(button) {
  display: none !important;
}
.welcome {
  text-align: center;
  padding: 25vh 18px;
  color: #90b3c9;
}
.welcome strong {
  font-size: 32px;
  letter-spacing: 7px;
  color: #3aefff;
}
* {
  box-sizing: border-box;
}
body {
  margin: 0;
  background: #08121b;
  color: #eff8ff;
  font:
    16px "Avenir Next",
    "Segoe UI",
    sans-serif;
}
header,
footer,
.bar,
nav,
button {
  display: flex;
  align-items: center;
}
header {
  flex-wrap: wrap;
  border-bottom: 1px solid #253744;
  padding: 20px 4%;
  gap: 12px;
  letter-spacing: 3px;
}
small,
footer,
aside p {
  font:
    13px "SFMono-Regular",
    monospace;
  letter-spacing: 0;
  color: #a6bdc9;
}
small {
  margin-left: auto;
}
main {
  margin: 36px auto;
  width: 92%;
  max-width: 1320px;
}
section {
  min-width: 0;
}
.bar,
footer {
  justify-content: space-between;
}
h1 {
  font-size: clamp(24px, 4vw, 36px);
  letter-spacing: -1px;
  margin: 0;
}
nav {
  background: #12232e;
  border-radius: 10px;
  padding: 3px;
}
button {
  cursor: pointer;
  border: none;
  background: none;
  color: #b1c6d0;
  padding: 0 15px;
  min-height: 44px;
  font: inherit;
  border-radius: 8px;
}
button:hover {
  color: white;
  background: #193445;
}
button[aria-pressed="true"] {
  background: #aff8ff;
  color: #08121b;
}
.field {
  margin: 22px 0 16px;
  border: 1px solid #284151;
  border-radius: 14px;
  overflow: hidden;
  background: #0a1925;
}
.field svg {
  display: block;
  width: 100%;
}
polygon {
  stroke: #aedcf34d;
  fill: none;
  stroke-width: 1;
}
.visited {
  fill: #198db966;
  stroke: #3493a1;
}
.large .visited {
  fill: #b5792266;
  stroke: #f3be64;
}
polyline {
  stroke: #3aefff;
  stroke-width: 3;
  stroke-linecap: round;
  stroke-linejoin: round;
  fill: none;
}
.singleton {
  fill: #fff;
  stroke: #08121b;
  stroke-width: 2;
}
.selected polyline {
  stroke: white;
  stroke-width: 4;
}
.field p {
  padding: 24px;
}
footer b {
  color: #65eeff;
}
@media (max-width: 550px) {
  small,
  footer {
    font-size: 11px;
  }
  button {
    padding: 0 10px;
    font-size: 14px;
  }
  main {
    margin-top: 22px;
  }
}
main {
  display: grid;
  grid-template-columns: 1fr 270px;
  gap: 4vw;
}
aside nav {
  margin-bottom: 20px;
}
aside nav button {
  flex: 1;
  justify-content: center;
}
.row {
  width: 100%;
  text-align: left;
  gap: 16px;
  border-bottom: 1px solid #253744;
  border-radius: 0;
  padding: 16px 10px;
}
.row[aria-pressed="true"] {
  color: #71f3ff;
  background: #0e2833;
}
.row small {
  display: block;
  margin: 6px 0 0;
}
aside p {
  line-height: 1.55;
  margin: 26px 8px;
}
@media (max-width: 850px) {
  main {
    grid-template-columns: 1fr;
    gap: 32px;
  }
}
dialog {
  background: #102230;
  color: white;
  border: 1px solid #476373;
  border-radius: 20px;
  width: min(380px, 92vw);
  padding: 24px;
}
dialog::backdrop {
  background: #020a14cc;
}
dialog p {
  margin: 14px 0;
}
.watch {
  margin: 16px auto;
  width: 138px;
  height: 138px;
  border: 4px solid #3aefff;
  border-radius: 50%;
  display: grid;
  align-content: center;
  text-align: center;
  background: #041424;
  font: 24px monospace;
}
input,
.pair {
  width: 100%;
  border-radius: 8px;
  padding: 12px;
  font-size: 16px;
}
.pair {
  justify-content: center;
  color: #041424;
  background: #80effc;
  margin: 12px 0;
}
.pair:hover {
  background: #bbeeff;
  color: #041424;
}
input {
  border: none;
}
footer {
  flex-wrap: wrap;
  gap: 6px;
}
[data-cluster] {
  color: #ffe49b;
  font-weight: 600;
}
</style>
