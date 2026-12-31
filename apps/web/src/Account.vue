<script setup lang="ts">
import { ref, nextTick, onMounted, onUnmounted } from "vue";
const emit = defineEmits<{ session: [active: boolean]; suspend: []; verified: [] }>();
const signedIn = ref(false);
const busy = ref(false);
const error = ref("");
// All work for one account lifetime is cancelled when that session ends.
let account = new AbortController();
let accountId: string | undefined;
let sessionCheck: AbortController | undefined;
let pairingChecks = new AbortController();
let checkingInitialSession = true;
function post(
  action: string,
  body: Record<string, unknown>,
  signal?: AbortSignal,
) {
  return fetch(`/v1/auth/${action}`, {
    method: "POST",
    signal,
    mode: "same-origin",
    credentials: "same-origin",
    redirect: "error",
    headers: { "X-Jetpack-CSRF": "1", "Content-Type": "application/json" },
    body: JSON.stringify(body),
  });
}
function clearSession() {
  account.abort();
  accountId = undefined;
  account = new AbortController();
  sessionCheck?.abort();
  pending.value?.abort();
  pending.value = undefined;
  busy.value = false;
  checkingInitialSession = false;
  signedIn.value = false;
  added.value = false;
  close();
  emit("session", false);
  void nextTick(() => {
    if (!signedIn.value) delete document.documentElement.dataset.checkingOwner;
  });
}
async function restore(lifetime?: AbortSignal) {
  // Inventory and pairing may verify concurrently. Only a new session
  // check supersedes both; neither may cancel a focus/visibility check.
  const check = lifetime ? pairingChecks : new AbortController();
  if (!lifetime) {
    pairingChecks.abort();
    pairingChecks = new AbortController();
    sessionCheck?.abort();
    sessionCheck = check;
  }
  const signal = lifetime
    ? AbortSignal.any([lifetime, account.signal, check.signal])
    : check.signal;
  if (checkingInitialSession) busy.value = true;
  // Account-bound operations have their own deadlines. A foreground check
  // must fail closed even if an outstanding fetch never settles on abort.
  const timer = lifetime ? undefined : window.setTimeout(() => {
    if (signal.aborted) return;
    clearSession();
    error.value = "Could not check your session.";
  }, 10000);
  try {
    const response = await fetch("/v1/me", {
      signal,
      cache: "no-store",
      mode: "same-origin",
      redirect: "error",
    });
    signal.throwIfAborted();
    if (response.status === 401) {
      clearSession();
      return;
    }
    if (response.status !== 200) throw new Error();
    const data: unknown = await response.json();
    signal.throwIfAborted();
    if (!data || typeof data !== "object" || !("id" in data) ||
        typeof data.id !== "string" || !data.id) throw new Error();
    if (accountId !== undefined && accountId.toLowerCase() !== data.id.toLowerCase()) clearSession();
    accountId = data.id;
    error.value = "";
    if (!signedIn.value) {
      signedIn.value = true;
      emit("session", true);
    }
    if (!lifetime) {
      // Flush the old owner's DOM (including top-layer dialogs) first.
      await nextTick();
      if (sessionCheck === check && document.visibilityState === "visible") {
        emit("verified");
        delete document.documentElement.dataset.checkingOwner;
      }
    }
    return true;
  } catch {
    if (signal.aborted) return;
    clearSession();
    error.value = "Could not check your session.";
  } finally {
    clearTimeout(timer);
    if (sessionCheck === check) {
      sessionCheck = undefined;
      if (checkingInitialSession) busy.value = false;
      checkingInitialSession = false;
    }
  }
}
// Do not start account-bound work with a cookie replaced in another tab.
async function verify(lifetime: AbortSignal) {
  const { signal } = account;
  if (!signedIn.value || sessionCheck || !(await restore(lifetime))) throw Error();
  signal.throwIfAborted();
  return binding();
}
function binding() {
  if (!signedIn.value || !accountId) throw Error();
  return { signal: account.signal, id: accountId };
}
defineExpose({ verify, binding, invalidate: clearSession });
function maskOwner() {
  // A reactive update alone would leave the previous DOM visible until flush.
  if (signedIn.value) {
    document.documentElement.dataset.checkingOwner = "";
    emit("suspend");
  }
}
function resume(event: PageTransitionEvent) {
  if (event.persisted) recheck();
}
function recheck() {
  maskOwner();
  // Authenticator/password-manager focus can return before a guest's login
  // completes. There is no old signed-in session to invalidate in that case.
  if (document.visibilityState === "visible" &&
      (signedIn.value || checkingInitialSession)) void restore();
}
onMounted(() => {
  void restore();
  window.addEventListener("focus", recheck);
  window.addEventListener("pagehide", maskOwner);
  window.addEventListener("pageshow", resume);
  document.addEventListener("visibilitychange", recheck);
});
onUnmounted(() => {
  account.abort();
  sessionCheck?.abort();
  pending.value?.abort();
  window.removeEventListener("focus", recheck);
  window.removeEventListener("pagehide", maskOwner);
  window.removeEventListener("pageshow", resume);
  document.removeEventListener("visibilitychange", recheck);
});
const supportsPasskeys =
  typeof window.PublicKeyCredential?.parseCreationOptionsFromJSON ===
    "function" &&
  typeof window.PublicKeyCredential?.parseRequestOptionsFromJSON ===
    "function" &&
  typeof window.PublicKeyCredential?.prototype.toJSON === "function" &&
  typeof navigator.credentials?.create === "function" &&
  typeof navigator.credentials?.get === "function";
const pending = ref<AbortController>();
const adding = ref(false);
const added = ref(false);
async function passkey(action: "register" | "login") {
  const register = action === "register";
  if (busy.value || signedIn.value !== register) return;
  error.value = "";
  busy.value = true;
  warning.value = "";
  const accountSignal = account.signal;
  const request = (pending.value = new AbortController());
  const signal = AbortSignal.any([accountSignal, request.signal]);
  try {
    const request = post(
      `passkey/${action}/options`,
      register ? { password: password.value } : {},
      signal,
    );
    password.value = "";
    const response = await request;
    signal.throwIfAborted();
    // Registration also uses 401 for a wrong current password/challenge.
    // Only /me can tell us whether the existing session has expired.
    if (register && response.status === 401) await restore();
    signal.throwIfAborted();
    if (response.status !== 200) throw new Error();
    const { options, challengeId } = await response.json();
    signal.throwIfAborted();
    if (!challengeId) throw new Error();
    const credential = register
      ? await navigator.credentials.create({
          signal,
          publicKey: PublicKeyCredential.parseCreationOptionsFromJSON(options),
        })
      : await navigator.credentials.get({
          signal,
          publicKey: PublicKeyCredential.parseRequestOptionsFromJSON(options),
        });
    if (!(credential instanceof PublicKeyCredential)) throw new Error();
    signal.throwIfAborted();
    pending.value = undefined;
    const result = await post(`passkey/${action}/verify`, {
      credential: credential.toJSON(),
      challengeId,
    }, signal);
    signal.throwIfAborted();
    if (register && result.status === 401) await restore();
    signal.throwIfAborted();
    if (result.status !== 204) throw new Error();
    if (register) {
      close();
      added.value = true;
    } else {
      await restore();
    }
  } catch {
    if (accountSignal.aborted) return;
    if (signal.aborted) {
      if (register) close();
      error.value = "Passkey request cancelled.";
    } else if (register)
      warning.value = "Passkey not added. Try again or cancel.";
    else
      error.value =
        "Could not sign in with a passkey. Try again or use your password.";
  } finally {
    if (!accountSignal.aborted) {
      pending.value = undefined;
      busy.value = false;
    }
  }
}
async function logout() {
  const { signal } = account;
  added.value = false;
  busy.value = true;
  error.value = "";
  try {
    const response = await post("logout", {}, signal);
    signal.throwIfAborted();
    if (response.status !== 204) throw new Error();
    clearSession();
  } catch {
    if (signal.aborted) return;
    error.value = "Could not log out. Try again.";
  } finally {
    if (!signal.aborted) busy.value = false;
  }
}
const dialog = ref<HTMLDialogElement>();
const signingIn = ref(false);
const email = ref("");
const password = ref("");
const warning = ref("");
const changing = ref(false);
const newPassword = ref("");
const confirmation = ref("");
const notice = ref("");
const emailInput = ref<HTMLInputElement>();
const passwordInput = ref<HTMLInputElement>();
function clearPasswords() {
  if (passwordInput.value) passwordInput.value.value = "";
  changing.value = false;
  password.value = newPassword.value = confirmation.value = "";
}
function close() {
  dialog.value?.close();
  signingIn.value = false;
  adding.value = false;
  clearPasswords();
  email.value = notice.value = warning.value = "";
}
async function submit() {
  if (busy.value) return;
  const { signal } = account;
  warning.value = notice.value = "";
  // Managers can fill either field without firing input events. Let the DOM
  // own login values across renders; keep the original pair for a required change.
  if (!changing.value) {
    if (!emailInput.value || !passwordInput.value) return;
    email.value = emailInput.value.value;
    password.value = passwordInput.value.value;
  }
  const credentials = { email: email.value, password: password.value };
  busy.value = true;
  try {
    if (changing.value) {
      if (Array.from(newPassword.value).length < 15) {
        warning.value = "Use at least 15 characters.";
        return;
      }
      if (newPassword.value !== confirmation.value) {
        warning.value = "Passwords do not match.";
        return;
      }
      const response = await post("change-password", {
        ...credentials,
        newPassword: newPassword.value,
      }, signal);
      signal.throwIfAborted();
      if (response.status !== 204) throw new Error();
      clearPasswords();
      notice.value = "Password changed. Sign in again with your new password.";
    } else {
      const response = await post("login", credentials, signal);
      signal.throwIfAborted();
      if (response.status === 204) {
        close();
        await restore();
        return;
      }
      if (
        response.status !== 403 ||
        (await response.json()).mustChangePassword !== true
      )
        throw new Error();
      signal.throwIfAborted();
      changing.value = true;
    }
    await nextTick();
    signal.throwIfAborted();
    passwordInput.value?.focus();
  } catch {
    if (signal.aborted) return;
    warning.value = changing.value
      ? "Could not change your password. Sign in again to retry."
      : "Could not sign in. Check your email and password and try again.";
    clearPasswords();
  } finally {
    if (!signal.aborted) busy.value = false;
  }
}
</script>
<template>
  <div class="account">
    <template v-if="signedIn">
      <span>Signed in</span>
      <button
        v-if="supportsPasskeys"
        :disabled="busy"
        @click="
          error = '';
          added = false;
          adding = true;
          nextTick(() => dialog?.showModal());
        "
      >
        Add passkey
      </button>
      <button :disabled="busy" @click="logout">Log out</button>
      <span v-if="added" role="status">Passkey added.</span>
      <dialog
        v-if="adding"
        ref="dialog"
        aria-labelledby="add-title"
        @cancel.prevent="!busy && close()"
      >
        <h2 id="add-title">Add passkey</h2>
        <form method="post" @submit.prevent="passkey('register')">
          <label
            >Current password<input
              type="password"
              autocomplete="current-password"
              v-model="password"
              required
              autofocus
              :readonly="busy"
          /></label>
          <p v-if="warning" role="alert">{{ warning }}</p>
          <button class="pair" type="submit" :disabled="busy">Continue</button>
          <button
            type="button"
            @click="pending ? pending.abort() : close()"
            :disabled="busy && !pending"
          >
            Cancel
          </button>
        </form>
      </dialog>
    </template>
    <template v-else>
      <button v-if="pending" @click="pending.abort()">Cancel</button>
      <button
        :disabled="busy"
        @click="
          error = '';
          signingIn = true;
        "
      >
        Sign in
      </button>
      <button
        v-if="supportsPasskeys"
        :disabled="busy"
        @click="passkey('login')"
      >
        Sign in with passkey
      </button>
      <dialog
        v-if="signingIn"
        ref="dialog"
        aria-labelledby="account-title"
        @vue:mounted="dialog?.showModal()"
        @cancel.prevent="!busy && close()"
      >
        <small>JETPACK / STAGING</small>
        <h2 id="account-title">
          {{ changing ? "Change password" : "Sign in" }}
        </h2>
        <p v-if="notice" role="status">{{ notice }}</p>
        <p v-if="changing">
          Your password is temporary. Choose a new password with at least 15
          characters.
        </p>
        <form
          :key="String(changing)"
          :id="changing ? 'change-password' : 'login'"
          :name="changing ? 'change-password' : 'login'"
          aria-labelledby="account-title"
          method="dialog"
          @submit.prevent="submit"
        >
          <label :for="changing ? 'change-email' : 'login-email'"
            >Email<input
              :id="changing ? 'change-email' : 'login-email'"
              type="email"
              name="email"
              autocomplete="username"
              ref="emailInput"
              :defaultValue="email"
              required
              autofocus
              :readonly="busy || changing"
          /></label>
          <template v-if="changing">
            <label
              >New password<input
                ref="passwordInput"
                type="password"
                name="newPassword"
                autocomplete="new-password"
                v-model="newPassword"
                required
                minlength="15"
                :readonly="busy"
            /></label>
            <label
              >Confirm new password<input
                type="password"
                name="confirmation"
                autocomplete="new-password"
                v-model="confirmation"
                required
                :readonly="busy"
            /></label>
          </template>
          <label v-else for="login-password"
            >Password<input
              id="login-password"
              ref="passwordInput"
              type="password"
              name="password"
              autocomplete="current-password"
              required
              :readonly="busy"
          /></label>
          <p v-if="warning" role="alert">{{ warning }}</p>
          <button class="pair" type="submit" :disabled="busy">
            {{ changing ? "Change password" : "Sign in" }}
          </button>
          <button type="button" @click="close" :disabled="busy">Cancel</button>
        </form>
      </dialog>
    </template>
    <span v-if="error" role="alert">{{ error }}</span>
  </div>
</template>
<style scoped>
.account {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 8px;
  margin-left: auto;
  letter-spacing: normal;
  color: #80effc;
}
.account button {
  border: 1px solid #476373;
}
[role="alert"] {
  color: #ffb6ac;
}
.account:has(dialog[open]) > button {
  visibility: hidden;
}
label {
  display: block;
  margin: 16px 0;
}
input {
  margin-top: 6px;
}
button:disabled {
  opacity: 0.65;
  cursor: wait;
}
</style>
