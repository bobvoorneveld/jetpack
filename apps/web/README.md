# Jetpack Web

Run `npm ci`, `npm run build`, then `npm test` (Linux Chromium). Use `npm run dev` for a loopback development server. The dev proxy only forwards `/health`. Opening `dist/index.html` directly does not bypass sign-in or provide an offline demo.

For staging, serve the built app over HTTPS with the API at `/v1` on the same origin. Serve `private/universe.json` at `/universe.json` only to authenticated users. The browser restores the session via `/v1/me` before requesting the demo data. The app never stores credentials in browser storage. Temporary passwords require replacement followed by a fresh sign-in.

This Vue prototype filters synthetic Missions and devices. The two axial layers use different display zooms. The grid sampler is illustrative, not the authoritative geographic crossing algorithm. Tracks and device pairing stay synthetic even when signed in.

**Exit demo** resets filters, the map layer and demo pairing. It preserves Mission edits and the account session. Reload to restore the original Missions. Use **Log out** to end the session.

Chromium tests use synthetic API responses, not a live service or real cookies. Set `JETPACK_EVIDENCE` to redirect test screenshots outside the checkout.
