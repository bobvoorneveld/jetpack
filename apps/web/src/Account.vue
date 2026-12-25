<script setup lang="ts">
import { ref, nextTick } from "vue";
const emit = defineEmits<{ session: [active: boolean] }>();
const signedIn = ref(false);
const busy = ref(false);
const error = ref("");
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
async function restore() {
  busy.value = true;
  try {
    const response = await fetch("/v1/me", {
      cache: "no-store",
      mode: "same-origin",
      redirect: "error",
    });
    if (response.status === 401) return;
    if (response.status !== 200 || !(await response.json()).id)
      throw new Error();
    signedIn.value = true;
    emit("session", true);
  } catch {
    error.value = "Could not check your session.";
  } finally {
    busy.value = false;
  }
}
void restore();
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
  const { signal } = (pending.value = new AbortController());
  try {
    const request = post(
      `passkey/${action}/options`,
      register ? { password: password.value } : {},
      signal,
    );
    password.value = "";
    const response = await request;
    if (response.status !== 200) throw new Error();
    const { options, challengeId } = await response.json();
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
    });
    if (result.status !== 204) throw new Error();
    if (register) {
      close();
      added.value = true;
    } else {
      signedIn.value = true;
      emit("session", true);
    }
  } catch {
    if (signal.aborted) {
      if (register) close();
      error.value = "Passkey request cancelled.";
    } else if (register)
      warning.value = "Passkey not added. Try again or cancel.";
    else
      error.value =
        "Could not sign in with a passkey. Try again or use your password.";
  } finally {
    pending.value = undefined;
    busy.value = false;
  }
}
async function logout() {
  added.value = false;
  busy.value = true;
  error.value = "";
  try {
    if ((await post("logout", {})).status !== 204) throw new Error();
    signedIn.value = false;
    emit("session", false);
  } catch {
    error.value = "Could not log out. Try again.";
  } finally {
    busy.value = false;
  }
}
const dialog = ref<HTMLDialogElement>();
const email = ref("");
const password = ref("");
const warning = ref("");
const changing = ref(false);
const newPassword = ref("");
const confirmation = ref("");
const notice = ref("");
const passwordInput = ref<HTMLInputElement>();
function clearPasswords() {
  changing.value = false;
  password.value = newPassword.value = confirmation.value = "";
}
function close() {
  dialog.value?.close();
  adding.value = false;
  clearPasswords();
  email.value = notice.value = warning.value = "";
}
async function submit() {
  if (busy.value) return;
  warning.value = notice.value = "";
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
      });
      if (response.status !== 204) throw new Error();
      clearPasswords();
      notice.value = "Password changed. Sign in again with your new password.";
    } else {
      const response = await post("login", credentials);
      if (response.status === 204) {
        signedIn.value = true;
        emit("session", true);
        close();
        return;
      }
      if (
        response.status !== 403 ||
        (await response.json()).mustChangePassword !== true
      )
        throw new Error();
      changing.value = true;
    }
    await nextTick();
    passwordInput.value?.focus();
  } catch {
    warning.value = changing.value
      ? "Could not change your password. Sign in again to retry."
      : "Could not sign in. Check your email and password and try again.";
    clearPasswords();
  } finally {
    busy.value = false;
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
          dialog?.showModal();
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
        ref="dialog"
        aria-labelledby="account-title"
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
        <form :key="String(changing)" method="post" @submit.prevent="submit">
          <label
            >Email<input
              type="email"
              name="email"
              autocomplete="username"
              v-model="email"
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
          <label v-else
            >Password<input
              ref="passwordInput"
              type="password"
              name="password"
              autocomplete="current-password"
              v-model="password"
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
