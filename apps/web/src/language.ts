import { computed, ref, watchEffect } from "vue";

// Keep the choice in memory only. Switching languages never remounts a session.
export const language = ref<"nl" | "en">(/^nl(?:-|$)/i.test(navigator.language) ? "nl" : "en");
watchEffect(() => {
  document.documentElement.lang = language.value;
});

const en = {
  language: "Language",
  welcome: "Sign in to explore your map.",
  staging: "STAGING",
  signIn: "Sign in",
  signedIn: "Signed in",
  signOut: "Log out",
  cancel: "Cancel",
  close: "Close",
  proceed: "Continue",
  email: "Email",
  password: "Password",
  currentPassword: "Current password",
  newPassword: "New password",
  confirmPassword: "Confirm new password",
  changePassword: "Change password",
  temporary: "Your password is temporary. Choose a new password with at least 15 characters.",
  tooShort: "Use at least 15 characters.",
  mismatch: "Passwords do not match.",
  changed: "Password changed. Sign in again with your new password.",
  changeFailed: "Could not change your password. Sign in again to retry.",
  sessionFailed: "Could not check your session.",
  loginFailed: "Could not sign in. Check your email and password and try again.",
  logoutFailed: "Could not log out. Try again.",
  passkeyLogin: "Sign in with passkey",
  addPasskey: "Add passkey",
  added: "Passkey added.",
  cancelled: "Passkey request cancelled.",
  addFailed: "Passkey not added. Try again or cancel.",
  passkeyFailed: "Could not sign in with a passkey. Try again or use your password.",

  loading: "Loading Missions…",
  layer: "Map layer",
  missionsFailed: "Could not load Missions.",
  empty: "No saved Missions yet.",
  tooLarge: "Map too large for this layer. Switch layers to try again.",
  noPositions: "No recorded positions.",
  routes: "All Mission routes",
  all: "All Missions",
  visited: "visited",
  galaxyScope: "(all Missions)",
  refresh: "Refresh Missions",
  unavailable: "Start time unavailable",
  fix: "fix",
  fixes: "fixes",
  gold: "Gold outlines the largest connected group of cells with all six neighbors visited, across all Missions.",

  devices: "Devices",
  inventory: "Account devices",
  checking: "Checking devices…",
  devicesFailed: "Could not load devices.",
  noDevices: "No paired devices.",
  refreshDevices: "Refresh devices",
  pair: "Pair device",
  pairing: "ACCOUNT PAIRING",
  paired: "Device paired",
  link: "Link your Jetpack",
  enterCode: "Enter the eight-digit code shown on your Jetpack.",
  code: "Pairing code",
  checkCode: "Check code",
  invalidCode: "Enter exactly eight digits.",
  name: "Name",
  fingerprint: "Fingerprint",
  review: "Approve only if these details match your device.",
  approve: "Approve device",
  compare: "Compare all six digits on both screens. Press the physical button on your Jetpack only if they match. Otherwise reject on the device and cancel here.",
  waiting: "Still waiting for physical confirmation.",
  confirmed: "Device confirmed. Finish to link it to your account.",
  finish: "Finish pairing",
  verifying: "Checking account devices…",
  verified: "Enrollment verified. Sync has not started.",
  server: "Waiting for the server…",
  timeout: "Pairing timed out. Start again with a fresh code.",
  uncertain: "Pairing could not be verified. Check your account’s devices before trying again.",
  cancelFailed: "Cancellation not verified. Reject on your device.",
  pairFailed: "Could not verify pairing. Reject any prompt and start again.",
};

const nl: typeof en = {
  language: "Taal",
  welcome: "Log in om je kaart te bekijken.",
  staging: "TESTOMGEVING",
  signIn: "Inloggen",
  signedIn: "Ingelogd",
  signOut: "Uitloggen",
  cancel: "Annuleren",
  close: "Sluiten",
  proceed: "Doorgaan",
  email: "E-mailadres",
  password: "Wachtwoord",
  currentPassword: "Huidig wachtwoord",
  newPassword: "Nieuw wachtwoord",
  confirmPassword: "Herhaal je nieuwe wachtwoord",
  changePassword: "Wachtwoord wijzigen",
  temporary: "Je wachtwoord is tijdelijk. Kies een nieuw wachtwoord van minstens 15 tekens.",
  tooShort: "Gebruik minstens 15 tekens.",
  mismatch: "De wachtwoorden komen niet overeen.",
  changed: "Je wachtwoord is gewijzigd. Log opnieuw in met je nieuwe wachtwoord.",
  changeFailed: "Je wachtwoord wijzigen is niet gelukt. Log opnieuw in en probeer het nog eens.",
  sessionFailed: "Kan je sessie niet controleren.",
  loginFailed: "Inloggen is niet gelukt. Controleer je e-mailadres en wachtwoord en probeer het opnieuw.",
  logoutFailed: "Uitloggen is niet gelukt. Probeer het opnieuw.",
  passkeyLogin: "Inloggen met een passkey",
  addPasskey: "Passkey toevoegen",
  added: "Passkey toegevoegd.",
  cancelled: "Verzoek om een passkey geannuleerd.",
  addFailed: "De passkey is niet toegevoegd. Probeer het opnieuw of annuleer.",
  passkeyFailed: "Inloggen met een passkey is niet gelukt. Probeer het opnieuw of gebruik je wachtwoord.",

  loading: "Missions laden…",
  layer: "Kaartlaag",
  missionsFailed: "Kan de Missions niet laden.",
  empty: "Nog geen opgeslagen Missions.",
  tooLarge: "De kaart is te groot voor deze laag. Kies de andere kaartlaag en probeer het opnieuw.",
  noPositions: "Geen gps-posities vastgelegd.",
  routes: "Routes van alle Missions",
  all: "Alle Missions",
  visited: "bezocht",
  galaxyScope: "(alle Missions)",
  refresh: "Missions vernieuwen",
  unavailable: "Starttijd niet beschikbaar",
  fix: "gps-punt",
  fixes: "gps-punten",
  gold: "De gouden lijn markeert de grootste aaneengesloten groep bezochte vakken waarvan je ook alle zes de aangrenzende vakken hebt bezocht. Alle Missions tellen mee.",

  devices: "Apparaten",
  inventory: "Mijn apparaten",
  checking: "Apparaten controleren…",
  devicesFailed: "Kan de apparaten niet laden.",
  noDevices: "Geen gekoppelde apparaten.",
  refreshDevices: "Apparatenlijst vernieuwen",
  pair: "Apparaat koppelen",
  pairing: "KOPPELEN AAN JE ACCOUNT",
  paired: "Apparaat gekoppeld",
  link: "Koppel je Jetpack",
  enterCode: "Voer de achtcijferige code op je Jetpack in.",
  code: "Koppelcode",
  checkCode: "Code controleren",
  invalidCode: "Voer precies acht cijfers in.",
  name: "Naam",
  fingerprint: "Vingerafdruk",
  review: "Keur het apparaat alleen goed als deze gegevens overeenkomen met die van je apparaat.",
  approve: "Apparaat goedkeuren",
  compare: "Vergelijk alle zes cijfers op beide schermen. Druk alleen op de fysieke knop van je Jetpack als alle cijfers overeenkomen. Zo niet, wijs het verzoek dan af op je Jetpack en annuleer het hier.",
  waiting: "Wachten op bevestiging met de knop op je Jetpack…",
  confirmed: "Je Jetpack heeft de koppeling bevestigd. Rond de koppeling aan je account af.",
  finish: "Koppeling afronden",
  verifying: "Apparaten in je account controleren…",
  verified: "De koppeling is bevestigd. De synchronisatie is nog niet gestart.",
  server: "Wachten op de server…",
  timeout: "De tijd om te koppelen is verstreken. Begin opnieuw met een nieuwe code.",
  uncertain: "Kan de koppeling niet bevestigen. Controleer eerst de apparaten in je account voordat je het opnieuw probeert.",
  cancelFailed: "Kan de annulering niet bevestigen. Wijs het verzoek af op je apparaat.",
  pairFailed: "Kan de koppeling niet bevestigen. Wijs eventuele verzoeken af en begin opnieuw.",
};

export type Message = keyof typeof en;
export const text = computed(() => language.value === "nl" ? nl : en);
const counts = computed(() => new Intl.NumberFormat(language.value));
const kilometres = computed(() => new Intl.NumberFormat(language.value, {
  minimumSignificantDigits: 2, maximumSignificantDigits: 2,
}));
const dutchDate = new Intl.DateTimeFormat("nl", { dateStyle: "long", timeZone: "UTC" });

export function count(value: number) {
  return counts.value.format(value);
}
export function scaleLabel(metres: number) {
  return metres >= 1000 ? `${kilometres.value.format(metres / 1000)} km` : `${count(Math.round(metres))} m`;
}
export function missionLabel(mission: { number: number; start: Date }) {
  const date = mission.start;
  const prefix = `Mission ${count(mission.number)} · `;
  if (Number.isNaN(date.getTime())) return prefix + text.value.unavailable;
  const [day, time] = date.toISOString().split("T");
  return `${prefix}${language.value === "nl" ? dutchDate.format(date) : day} ${time.slice(0, 8)} UTC`;
}
