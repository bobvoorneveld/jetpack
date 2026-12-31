# Jetpack Web

Run `npm ci`, `npm run build`, then `npm test` (Linux Chromium). Use `npm run dev` for a loopback development server. The dev proxy only forwards `/health`. Opening `dist/index.html` directly does not bypass sign-in or provide an offline demo.

For staging, serve the built app over HTTPS with the API at `/v1` on the same origin. Serve `private/universe.json` at `/universe.json` only to authenticated users. The browser restores the session via `/v1/me` before requesting the demo data. The app never stores credentials in browser storage. Temporary passwords require replacement followed by a fresh sign-in.

**Sign in** mounts a fresh dialog on each open. The form reads the displayed email and password on submit, even when autofill sends no input events. Cancel or Escape dismisses the idle dialog and removes both fields. The browser tests simulate autofill, not an installed password manager. To check a specific manager, use a synthetic test account in an isolated profile: check that it offers the saved login on first open and after Cancel → Sign in, then fill both fields and press Enter without editing. Expect the signed-in dashboard.

This Vue prototype filters synthetic Missions and devices. The two axial layers use different display zooms. The grid sampler is illustrative, not the authoritative geographic crossing algorithm. Tracks stay synthetic even when signed in.

**Devices → Account devices** loads the signed-in account’s active devices from `GET /v1/devices`, separately from the demo filters. Each entry has `deviceId`, `fingerprint`, `name` and `model` in the `devices` array. Use **Refresh devices** to recheck. Revocation is not available here.

**Pair device** follows the [P4 user flow](../../docs/pairing/README.md). Every user pairing request and inventory read sends the same-origin session cookie, `X-Jetpack-CSRF: 1` and `X-Jetpack-Account` from `/v1/me`. The hosted API must check the account against the authenticated session, never use the header as authorization. Compare the six digits on both screens before pressing the physical button. **Finish pairing** submits enrollment once. A matching receipt refreshes the list. HTTP 503 means enrollment failed, even if the device is already listed. If the receipt is lost or the outcome is unknown (HTTP 504), the browser checks the full fingerprint against a fresh inventory instead of replaying enrollment. If still uncertain, refresh the list before trying again. Pairing does not start sync or change the demo filters.

**Exit demo** resets filters and the map layer. It preserves Mission edits and the account session. Reload to restore the original Missions. Use **Log out** to end the session.

Chromium tests use synthetic API responses, not a live service or real cookies. Set `JETPACK_EVIDENCE` to redirect test screenshots outside the checkout.
