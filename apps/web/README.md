# Jetpack Web

Run `npm ci`, `npm run build`, then `node --test --test-concurrency=1 test/*.mjs` (Linux Chromium). Use `npm run dev` for a loopback development server. The dev proxy only forwards `/health`. Opening `dist/index.html` directly does not bypass sign-in.

Serve the built app over HTTPS with the API at `/v1` on the same origin. The browser restores the session via `/v1/me`. Temporary passwords require replacement followed by a fresh sign-in. Use **Log out** to end the session.

**Sign in** mounts a fresh dialog on each open. The form reads the displayed email and password on submit, even when autofill sends no input events. Cancel or Escape dismisses the idle dialog and removes both fields. The browser tests simulate autofill, not an installed password manager. To check a specific manager, use a synthetic test account in an isolated profile: check that it offers the saved login on first open and after Cancel → Sign in, then fill both fields and press Enter without editing. Expect the signed-in dashboard.

## Language and artwork

The app starts in Dutch for a Dutch browser language (`nl`, including `nl-NL` and `nl-BE`) and in English otherwise. Use **NL / EN** in the header before or after signing in. The switch updates the page language, labels, messages, Mission dates and numbers without reloading the account or changing the selected route or layer. Times remain UTC. Reloading uses the browser language again; the app stores no language preference. Browser and system prompts follow their own language settings.

The build embeds both PNGs in `dist/index.html` as `data:` URLs. Keep `img-src data:` enabled; no image host is needed. `src/LaunchDelta.png` and `src/AppIcon.png` are byte-for-byte copies of `LaunchDelta.imageset/Delta-3x.png` and `AppIcon.appiconset/Delta.png` in the iOS asset catalog at `db4ad8c`. When updating the artwork, verify both originals and update the SHA-256 expectations in `test/web.mjs`.

After building, run `node --test --test-name-pattern='embedded iOS|language preference|Dutch' test/web.mjs` for the focused synthetic checks. These decode and draw the embedded images under a data-only image policy, check the single-file output and exercise language selection, account errors, pairing and Mission views. They do not inspect the browser tab itself.

## Private Universe

The [gateway integration test](../../infra/staging/device_chain.py) checks the paused synthetic Mission after sign-in and reload: **Sparks** must show `1 Spark visited` and **Sectors** must show `1 Sector visited`.

After building, run `node --test --test-name-pattern='owner reload' test/web.mjs` to check a change while the dashboard is open. The browser fixture adds a Mission to the owner's index, not through an upload. Reload must fetch the new detail and show both Missions, with visited cells increasing from 1 to 5 Sparks and 1 to 3 Sectors. Reloading as another account must neither request nor display the new Mission and must show only that account's single Spark and Sector.

In both languages the map uses **Spark** or **Sector** for one visit and the plural for zero or multiple cells. A Mission without positions shows zero visits; an unavailable layer shows no count. Each Mission button keeps its number and UTC start label as its accessible name. Its accessible description gives the visible duration and GPS fix count. The browser tests check these descriptions in Chromium’s accessibility tree before and after switching languages.

**Missions** lists saved recordings by UTC start time, duration (minutes:seconds) and fix count. Select one to fit and highlight its route, or **All Missions** for the complete map. **Refresh Missions** reloads the account’s data after sync. There are no sample routes, public track links or editing controls. Points and hexagons are projected locally in Web Mercator, north up. No external tiles or geocoding are requested. A dot marks a single fix; separate segments and separate Missions are never connected.

**Sparks** and **Sectors** independently count cells touched by the displayed tracks. The gold outline marks the Galaxy: the largest edge-connected group of visited cells with all six neighbors visited. Its total always covers all saved Missions on the active layer, even when the map is focused on one route. If a layer exceeds its processing budget, switch layers rather than relying on partial counts.

The API and gateway must allow cookie-authenticated `GET /v1/missions` (account ID and summaries) and `GET /v1/missions/<uuid>` (account ID, Mission ID and segments of longitude/latitude pairs in degrees). Both send `X-Jetpack-CSRF: 1` and `X-Jetpack-Account` from `/v1/me`, not device authorization. The browser validates the owner, IDs and fix counts, and rechecks the session before displaying a complete snapshot. A failed read is not an empty map. Refresh clears the previous snapshot and has a one-minute deadline. **Devices** remains available during loading. The browser allows up to four concurrent detail reads, spaces Mission request starts at least 70 ms apart and allows 15 seconds per Mission request. HTTP 429 pauses the queue for at least one second, then two seconds on a second rejection, respecting longer `Retry-After` delays within the refresh deadline. Each read gets at most two retries. The index and details share a 16 MiB decoded body budget, enforced while streaming before parsing. A failed or oversized snapshot shows an error rather than partial history.

Returning to the tab hides private content immediately and interrupts pending Mission reads. The browser checks `/v1/me` again with a 10-second deadline. A confirmed unchanged owner retains their selection or restarts interrupted reads. Logout, failed foreground verification or account replacement clears the old state and cancels outstanding account work. The app does not save tracks or credentials in browser storage.

Same-owner restarts respect the remaining HTTP 429 cooldown. Only the next allowed request time carries over from the interrupted queue. The one-minute refresh deadline includes the final identity check, even if the network ignores cancellation. A start time outside the browser’s date range shows **Start time unavailable** without hiding the route.

## Devices

**Devices → Account devices** loads the signed-in account’s active devices from `GET /v1/devices`, separately from Mission selection. Each entry has `deviceId`, `fingerprint`, `name` and `model` in the `devices` array. Use **Refresh devices** to recheck. The panel has no demo filters or sample Missions. Revocation is not available here.

**Pair device** follows the [P4 user flow](../../docs/pairing/README.md). Every user pairing request and inventory read sends the same-origin session cookie, `X-Jetpack-CSRF: 1` and `X-Jetpack-Account` from `/v1/me`. The hosted API must check the account against the authenticated session, never use the header as authorization. Compare the six digits on both screens before pressing the physical button. **Finish pairing** submits enrollment once. A matching receipt refreshes the list. HTTP 503 means enrollment failed, even if the device is already listed. If the receipt is lost or the outcome is unknown (HTTP 504), the browser checks the full fingerprint against a fresh inventory instead of replaying enrollment. If still uncertain, refresh the list before trying again. Pairing does not start sync or change Mission selection.

Chromium tests use synthetic API responses, not a live service or real cookies. After account replacement or logout and sign-in, they wait for the empty device list and check that the previous pairing name is gone. The passkey sign-in test also verifies registration with the current password. Set `JETPACK_EVIDENCE` to redirect test screenshots outside the checkout.