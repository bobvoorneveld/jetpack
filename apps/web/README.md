# Jetpack Web

Run `npm ci`, `npm run build`, then `npm test` (Linux Chromium). Use `npm run dev` for a loopback development server. The dev proxy only forwards `/health`. Opening `dist/index.html` directly does not bypass sign-in or provide an offline demo.

For staging, serve the built app over HTTPS with the API at `/v1` on the same origin. Serve `private/universe.json` at `/universe.json` only to authenticated users. The browser restores the session via `/v1/me` before requesting the demo data. The app never stores credentials in browser storage. Temporary passwords require replacement followed by a fresh sign-in.

This Vue prototype filters synthetic Missions and devices. The two axial layers use different display zooms. The grid sampler is illustrative, not the authoritative geographic crossing algorithm. Tracks stay synthetic even when signed in.

**Devices → Pair device** uses the [P4 user flow](../../docs/pairing/README.md), not a simulated code. It requires the same-origin hosted pairing and enrollment endpoints, which are not yet implemented. Compare the six digits on both screens before pressing the physical button. Enrollment requires a separate **Finish pairing** action and does not start sync or change the demo filters. After an uncertain enrollment response, do not repeat it: check the owner’s device list when available. P4 does not yet specify a device-list response schema, so this client cannot reconcile a lost receipt.

**Exit demo** resets filters and the map layer. It preserves Mission edits and the account session. Reload to restore the original Missions. Use **Log out** to end the session.

Chromium tests use synthetic API responses, not a live service or real cookies. Set `JETPACK_EVIDENCE` to redirect test screenshots outside the checkout.
