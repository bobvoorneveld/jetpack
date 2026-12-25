<script setup lang="ts">
import { ref, computed, watch } from "vue";
import { type Mission, grid, basemap } from "./grid";
import Account from "./Account.vue";
import { parseMissions } from "./missions";
const background = computed(() => basemap(large.value));
const demo = ref<Mission[]>([]);
const authorized = ref(false),
  unavailable = ref(false);
const confirmRemoval = ref<HTMLDialogElement>();
const removed = ref<{ mission: Mission; index: number }>();
function removeSelected() {
  const index = demo.value.findIndex((m) => m.name === selected.value);
  if (index < 0 || devices.value || !authorized.value) return;
  confirmRemoval.value?.close();
  removed.value = { mission: demo.value.splice(index, 1)[0]!, index };
  reset();
}
function undo() {
  if (removed.value) {
    demo.value.splice(removed.value.index, 0, removed.value.mission);
    removed.value = undefined;
  }
}
let generation = 0;
let pendingUniverse: AbortController | undefined;
async function session(enabled: boolean) {
  const seq = ++generation;
  pendingUniverse?.abort();
  pendingUniverse = undefined;
  authorized.value = false;
  removed.value = undefined;
  demo.value = [];
  unavailable.value = false;
  paired.value = false;
  code.value = "";
  reset();
  large.value = false;
  active.value = true;
  if (!enabled) return;
  const request = (pendingUniverse = new AbortController());
  try {
    const res = await fetch("/universe.json", {
      signal: request.signal,
      mode: "same-origin",
      cache: "no-store",
      redirect: "error",
    });
    if (!res.ok) throw Error();
    const data = await res.json();
    if (seq !== generation) return;
    demo.value = parseMissions(data);
    authorized.value = true;
  } catch {
    if (seq === generation) unavailable.value = true;
  } finally {
    if (pendingUniverse === request) pendingUniverse = undefined;
  }
}
const missing = ref(new Set<string>());
const large = ref(false);
const active = ref(true),
  devices = ref(false),
  selected = ref("");
watch([large, active, authorized], () => missing.value.clear());
const label = computed(() => (devices.value ? "device" : "name"));
const paired = ref(false),
  code = ref(""),
  step = ref(0),
  invalid = ref(false);
const popup = ref<HTMLDialogElement>();
function startPair() {
  step.value = 0;
  code.value = "";
  invalid.value = false;
  popup.value?.showModal();
}
function check() {
  invalid.value = code.value !== "483291";
  if (!invalid.value) step.value = 1;
}
const options = computed(() => [
  ...new Set(demo.value.map((m) => m[label.value])),
  ...(paired.value && devices.value ? ["Explorer 01"] : []),
]);
const routes = computed(() =>
  active.value
    ? demo.value.filter(
        (m) => !selected.value || m[label.value] === selected.value,
      )
    : [],
);
function reset(byDevice = false) {
  devices.value = byDevice;
  selected.value = "";
}
const universe = computed(() => grid(demo.value, large.value));
function addSample() {
  if (!authorized.value || demo.value.some((m) => m.name === "Garden sweep"))
    return;
  const track: [number, number][] = [];
  for (let r = -2; r <= 2; r++) {
    const q = r % 2 ? 3 : -3;
    track.push([q, r], [-q, r]);
  }
  demo.value.push({ name: "Garden sweep", device: "Jetpack Lite", track });
  removed.value = undefined;
  reset();
}
const map = computed(() => grid(routes.value, large.value));
</script>
<template>
  <header>
    <svg width="32" height="32" viewBox="0 0 32 32">
      <path fill="#3aefff" d="M16 1L31 30 16 24 1 30Z" />
      <path fill="white" d="M16 1V24L1 30Z" /></svg
    ><strong>JETPACK</strong
    ><small v-if="authorized && active">Synthetic Demo</small>
    <Account @session="session" />
  </header>
  <div v-if="!authorized" class="welcome">
    <strong>JETPACK</strong>
    <p>
      {{
        unavailable
          ? "Session unavailable. Reload to try again."
          : "Sign in to explore your map."
      }}
    </p>
  </div>
  <main v-else-if="active">
    <section>
      <div class="bar">
        <h1>Universe</h1>
        <nav>
          <button :aria-pressed="!large" @click="large = false">Sparks</button
          ><button :aria-pressed="large" @click="large = true">Sectors</button>
        </nav>
      </div>
      <div class="field" :class="{ large }">
        <svg
          viewBox="0 0 800 520"
          role="img"
          aria-label="Groningen · Martinitoren"
        >
          <g class="roads">
            <image
              v-for="tile in background.tiles"
              :key="tile.url"
              :href="tile.url"
              :x="tile.x"
              :y="tile.y"
              width="256.5"
              height="256.5"
              @error="($event.target as SVGImageElement).isConnected && missing.add(tile.url)"
              @load="missing.delete(tile.url)"
            />
          </g>
          <polygon
            v-for="c in map.cells"
            :key="c.points"
            :points="c.points"
            :class="{ visited: c.visited }"
          />
          <path
            v-if="universe.clusterSize"
            class="cluster"
            :d="universe.outline.join(' ')"
            fill="none"
            stroke="#ffe49b"
            stroke-width="4"
            stroke-linecap="round"
            vector-effect="non-scaling-stroke"
          />
          <polyline
            v-for="(line, i) in map.paths"
            :key="i"
            :points="line.join(' ')"
          />
          <circle
            v-for="(line, i) in map.paths"
            :key="'end' + i"
            :cx="line.at(-1)?.[0]"
            :cy="line.at(-1)?.[1]"
            r="5"
            fill="white"
            stroke="#062832"
            stroke-width="2"
          />
          <path d="M400 249l9 19-9 -4-9 4z" fill="white" stroke="#022430">
            <title>Martinitoren</title>
          </path>
          <g transform="translate(18 492)" fill="white">
            <rect
              x="-8"
              y="-22"
              :width="background.bar + 16"
              height="43"
              fill="#071420"
              rx="4"
            />
            <text font-size="16">500 m</text>
            <path
              :d="`M0 5 v6 h${background.bar} v-6`"
              stroke="white"
              stroke-width="2"
              fill="none"
            />
          </g>
        </svg>
        <a
          href="https://www.openstreetmap.org/copyright"
          target="_blank"
          rel="noopener"
          >© OpenStreetMap contributors</a
        ><span v-if="missing.size" class="notice">Map tiles unavailable</span>
      </div>
      <footer>
        <b>{{ map.count }} {{ large ? "Sectors" : "Sparks" }} visited</b
        ><span aria-live="polite" :data-cluster="universe.clusterSize"
          >Largest cluster · {{ universe.clusterSize }}
          {{
            large
              ? universe.clusterSize === 1
                ? "Sector"
                : "Sectors"
              : universe.clusterSize === 1
                ? "Spark"
                : "Sparks"
          }}</span
        >
      </footer>
    </section>
    <aside>
      <nav>
        <button :aria-pressed="!devices" @click="reset()">Missions</button
        ><button :aria-pressed="devices" @click="reset(true)">Devices</button>
      </nav>
      <button
        v-if="!devices && !options.includes('Garden sweep')"
        @click="addSample"
      >
        Add demo Mission
      </button>
      <button class="pair" v-if="devices && !paired" @click="startPair">
        Pair device
      </button>
      <dialog ref="popup" aria-labelledby="pairTitle">
        <small>JETPACK / LOCAL SIMULATION</small>
        <h2 id="pairTitle">
          {{
            ["Enter pairing code", "Check your Jetpack", "Demo device paired"][
              step
            ]
          }}
        </h2>
        <template v-if="step === 0"
          ><p>
            Choose Pair on your Jetpack. For this walkthrough use the sample
            display below.
          </p>
          <div class="watch"><small>PAIR</small>483 291</div>
          <form @submit.prevent="check">
            <input
              aria-label="Demo pairing code"
              v-model="code"
              inputmode="numeric"
              placeholder="6 digits"
              maxlength="6"
              autocomplete="off"
            />
            <p role="alert" v-if="invalid">Code not recognized. Try 483291.</p>
            <button class="pair">Check code</button>
          </form></template
        >
        <template v-else-if="step === 1"
          ><p>Explorer 01 · Jetpack Lite</p>
          <p>Confirm only if both screens show 483 291.</p>
          <button
            class="pair"
            @click="
              paired = true;
              step = 2;
            "
          >
            Confirm pairing
          </button></template
        >
        <p v-else>
          Explorer 01 now appears under Devices. No physical device was
          connected. Reload to reset.
        </p>
        <button @click="popup?.close()">
          {{ step === 2 ? "Close" : "Cancel" }}
        </button>
      </dialog>
      <button class="row" :aria-pressed="!selected" @click="selected = ''">
        All {{ devices ? "devices" : "Missions" }}
      </button>
      <button
        class="row"
        v-for="(item, i) in options"
        :key="item"
        :aria-label="item"
        :aria-pressed="selected === item"
        @click="selected = item"
      >
        <span>0{{ i + 1 }}</span>
        <div>
          {{ item
          }}<small>{{
            devices
              ? demo.filter((m) => m.device === item).length + " recorded"
              : demo[i]!.device
          }}</small>
        </div>
      </button>
      <button
        v-if="!devices && selected"
        class="danger"
        @click="confirmRemoval?.showModal()"
      >
        Remove Mission
      </button>
      <dialog ref="confirmRemoval" aria-labelledby="remove-title">
        <small>JETPACK / SYNTHETIC DEMO</small>
        <h2 id="remove-title">Remove “{{ selected }}”?</h2>
        <p>
          This hides the route and its unique discoveries from this demo. Reload
          to restore all samples. No saved ride will be deleted.
        </p>
        <button autofocus @click="confirmRemoval?.close()">Cancel</button>
        <button class="danger" @click="removeSelected">Remove from demo</button>
      </dialog>
      <div role="status" v-if="removed">
        {{ removed.mission.name }} removed. <button @click="undo">Undo</button>
      </div>
      <p>
        The gold outline marks the largest connected group of visited cells with
        all six neighbors visited. It covers all Missions, even when filtered.
      </p>
      <button
        @click="
          active = false;
          paired = false;
          code = '';
          reset();
          large = false;
        "
      >
        Exit demo
      </button>
    </aside>
  </main>
  <main v-else>
    <section>
      <h1>Demo closed</h1>
      <p>Explore a sample Universe.</p>
      <button aria-pressed="true" @click="active = true">Open demo</button>
    </section>
  </main>
</template>
<style>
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
  stroke-width: 2.6;
  stroke-linejoin: round;
  fill: none;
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
.row span {
  font: 13px monospace;
  color: #85a4b8;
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
.field {
  position: relative;
}
.roads {
  filter: invert(1) hue-rotate(180deg) saturate(0.38) brightness(1.35);
  opacity: 0.84;
}
.field a,
.notice {
  position: absolute;
  bottom: 0;
  right: 0;
  color: white;
  background: #091621eb;
  padding: 4px 7px;
  font: 11px sans-serif;
}
.notice {
  top: 0;
  bottom: auto;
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
.watch small {
  margin: 0 0 8px;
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
button.danger {
  color: #ffb6ae;
  border: 1px solid #94484d;
  background: #391d28;
  padding: 10px 12px;
  border-radius: 10px;
  margin: 6px 0;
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
