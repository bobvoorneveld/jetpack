# Jetpack | Hosted authentication and web backlog

Planning snapshot for issues #23–37. GitHub issues supersede this snapshot. Email and password come first; Apple sign-in is optional. Single managed service; no self-hosting or alternate server selector. Each ticket can start against synthetic fixtures; dependencies refer to integration.

## A1 — API: guard GET /v1/me with an injectable session lookup

Parent: #19 · Dependencies: #18

Return only {id} from a valid user session. Two users, forged owner parameters, missing, expired, revoked and device tokens. Fail closed and disable caching.

**Required TDD:** Full baseline before edits. For each behavior show a failing assertion first, minimal implementation, focused pass and full suite. Attach evidence. English only; synthetic data, no private tracks or secrets.

## P1 — API: single-use pairing invitations

Parent: #19 · Dependencies: #18

Bind a high-entropy invitation to the device key fingerprint. Expire at five minutes. Reject mismatches and replay; simultaneous approvals yield one winner.

**Required TDD:** Full baseline before edits. For each behavior show a failing assertion first, minimal implementation, focused pass and full suite. Attach evidence. English only; synthetic data, no private tracks or secrets.

## A2 — API: verify Sign in with Apple and resolve identities

Parent: #19 · Dependencies: None

POST /v1/auth/apple. Verify signature via trusted rotating Apple keys, issuer, audience, expiry and single-use nonce, exchange code server-side. Resolve issuer + subject to a stable UUID, never merge by email. Use local signed fixtures.

**Required TDD:** Full baseline before edits. For each behavior show a failing assertion first, minimal implementation, focused pass and full suite. Attach evidence. English only; synthetic data, no private tracks or secrets.

## A3 — API: rotate sessions and revoke on logout

Parent: #19 · Dependencies: None

Issue opaque access tokens for 15 minutes; rotate 90-day refresh tokens atomically, detect reuse and invalidate family. Test expiry, races and logout. Store digests, no secret logging.

**Required TDD:** Full baseline before edits. For each behavior show a failing assertion first, minimal implementation, focused pass and full suite. Attach evidence. English only; synthetic data, no private tracks or secrets.

## A4 — API: persist accounts, devices and session state

Parent: #19 · Dependencies: None

PostgreSQL constraints and migrations for unique identities, owner-scoped devices, token digests and atomic rotation and pairing. Verify restart, rollback and cross-account denial. Coordinate with #20.

**Required TDD:** Full baseline before edits. For each behavior show a failing assertion first, minimal implementation, focused pass and full suite. Attach evidence. English only; synthetic data, no private tracks or secrets.

## P2 — API: expose pairing, inventory and device revocation

Parent: #19 · Dependencies: A1, P1, A4

Authenticated user only. POST /v1/devices/pair after proof of key possession and explicit approval. GET /v1/devices and DELETE /v1/devices/{id}. Test cross-account attempts, collisions and immediate invalidation.

**Required TDD:** Full baseline before edits. For each behavior show a failing assertion first, minimal implementation, focused pass and full suite. Attach evidence. English only; synthetic data, no private tracks or secrets.

## P3 — API: exchange a device challenge for scoped access

Parent: #19 · Dependencies: A3, A4

Single-use expiring server challenge bound to device, context and intended audience. Verify signature using a maintained library, issue 15-minute device token. Reject revoked, replayed and mismatched proofs.

**Required TDD:** Full baseline before edits. For each behavior show a failing assertion first, minimal implementation, focused pass and full suite. Attach evidence. English only; synthetic data, no private tracks or secrets.

## A5 — API: enforce ownership and device permissions on sync

Parent: #19 · Dependencies: A1, P3

Apply owner isolation to reads and writes for #20–22. Devices may upload own Missions and sync discoveries, never read historic tracks, delete or administer accounts. Exercise two users and revoked access.

**Required TDD:** Full baseline before edits. For each behavior show a failing assertion first, minimal implementation, focused pass and full suite. Attach evidence. English only; synthetic data, no private tracks or secrets.

## A6 — API: connect Apple login and persistent sessions

Parent: #19 · Dependencies: A1, A2, A3, A4

Wire A2–A4 to A1 and refresh/logout. Test login to me to logout with synthetic accounts, rate limits, generic errors and no credentials in logs. No fallback login.

**Required TDD:** Full baseline before edits. For each behavior show a failing assertion first, minimal implementation, focused pass and full suite. Attach evidence. English only; synthetic data, no private tracks or secrets.

## I1 — iOS: sign in and manage devices

Parent: #19 · Dependencies: A6, P2 for integration

Native Apple sign-in, Keychain storage, QR scan and explicit confirmation over authenticated Bluetooth. List and revoke own devices. Offline recording never requires a live session.

**Required TDD:** Full baseline before edits. For each behavior show a failing assertion first, minimal implementation, focused pass and full suite. Attach evidence. English only; synthetic data, no private tracks or secrets.

## F1 — Firmware: pair securely and reconnect offline-first

Parent: #8 · Dependencies: P2, P3 for integration

Per-device key, temporary QR, authenticated BLE bootstrap, compare confirmation code, never export private keys. Reconnect and sync after offline use. Revocation must not disable local recording.

**Required TDD:** Full baseline before edits. For each behavior show a failing assertion first, minimal implementation, focused pass and full suite. Attach evidence. English only; synthetic data, no private tracks or secrets.

## W1 — Web: Vue 3 and TypeScript private dashboard

Parent: #7 · Dependencies: None

Build apps/web with synthetic data behind a typed API adapter. Render signed-out, empty, loaded and failed states for Universe, Missions and devices. Test logout clears data and prevent stale account responses.

**Required TDD:** Full baseline before edits. For each behavior show a failing assertion first, minimal implementation, focused pass and full suite. Attach evidence. English only; synthetic data, no private tracks or secrets.

## W2 — Web: hosted browser session and passkeys

Parent: #7 · Dependencies: W4 and A8 for integration

Same-origin secure HttpOnly cookie, CSRF defenses, no tokens in web storage. Enroll passkeys from a verified session only. Test origin, challenge expiry, replay and logout.

**Required TDD:** Full baseline before edits. For each behavior show a failing assertion first, minimal implementation, focused pass and full suite. Attach evidence. English only; synthetic data, no private tracks or secrets.

## W3 — Web: connect the private map and device inventory

Parent: #7 · Dependencies: W1, W4, P2, #22 for integration

Integrate existing #7 map scope and own device list with revocation confirmation. Check empty, forbidden and signed-out states; no public track links.

**Required TDD:** Full baseline before edits. For each behavior show a failing assertion first, minimal implementation, focused pass and full suite. Attach evidence. English only; synthetic data, no private tracks or secrets.

## O1 — OTA: publish signed firmware metadata independently of user login

Parent: #8 · Dependencies: None

Public releases per hardware and channel. No user tokens required. Validate signature and target before installation. Test failed downloads and rollback; never interrupt recording.

**Required TDD:** Full baseline before edits. For each behavior show a failing assertion first, minimal implementation, focused pass and full suite. Attach evidence. English only; synthetic data, no private tracks or secrets.
