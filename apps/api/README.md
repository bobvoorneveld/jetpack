# Jetpack API

Hummingbird listens on `127.0.0.1:18080`. `GET /health` checks process liveness, not database readiness. `GET /v1/me` accepts an opaque `Authorization: Bearer …` and returns only the authenticated user's UUID as JSON. Missing configuration, lookup errors, unknown, device, expired and revoked sessions return 401. Identity responses use `Cache-Control: no-store`.

## Verify from apps/api

Use Swift 6.1, Python 3.11+ with a disposable virtual environment, Linux with `libargon2.so.1`, `libsodium.so.23` (libsodium 1.0.18 or newer with that ABI) and the system CA bundle, local Docker Engine via `/var/run/docker.sock`, and a free loopback port (`JETPACK_TEST_PORT`, default 28135). The smoke harness refuses staging port 18080.

```sh
python3 -m venv "$TMPDIR/jetpack-passkey-test"
. "$TMPDIR/jetpack-passkey-test/bin/activate"
python3 -m pip install -r infra/requirements-passkey.txt
swift test -j 2
swift build -j 2 && python3 infra/smoke.py
```

The second command starts a disposable `postgres:16` container (1 CPU, 256 MiB, random host port on 127.0.0.1), generates temporary credentials and a self-signed localhost certificate, applies the migrations, seeds synthetic identities and calls the real executable over HTTP. It tests TLS trust and name failures, invalid credentials, query errors, revocation, expiry, device ownership and digest replay. It removes the container and stops its API processes on exit. No existing database is used.

## Run with a dedicated database

Supply `PGHOST` (certificate DNS hostname), `PGPORT`, `PGDATABASE`, `PGUSER`, `PGPASSWORD` and `PGSSLROOTCERT` (readable PEM CA file) through the process environment. For DigitalOcean Managed PostgreSQL use the cluster endpoint, assigned port and downloaded cluster CA. Inject credentials from a secret manager, never source control. The API always requires TLS with full chain and hostname verification; it does not read `PGSSLMODE` or allow plaintext fallback.

Apply each numbered migration **once** in order with a migration role, then switch to an application role with schema usage and SELECT on `public.sessions`. No DDL runs at startup.

```sh
PGSSLMODE=verify-full psql -X -v ON_ERROR_STOP=1 -f infra/migrations/001_identity.sql
PGSSLMODE=verify-full psql -X -v ON_ERROR_STOP=1 -f infra/migrations/002_email_credentials.sql
PGSSLMODE=verify-full psql -X -v ON_ERROR_STOP=1 -f infra/migrations/003_temporary_credentials.sql
PGSSLMODE=verify-full psql -X -v ON_ERROR_STOP=1 -f infra/migrations/004_passkeys.sql
PGSSLMODE=verify-full psql -X -v ON_ERROR_STOP=1 -f infra/migrations/005_pairing.sql
PGSSLMODE=verify-full psql -X -v ON_ERROR_STOP=1 -f infra/migrations/006_device_challenges.sql
PGSSLMODE=verify-full psql -X -v ON_ERROR_STOP=1 -f infra/migrations/007_missions.sql
PGSSLMODE=verify-full psql -X -v ON_ERROR_STOP=1 -f infra/migrations/008_mission_chunks.sql
# Switch PGUSER and PGPASSWORD to the application credentials.
swift run -j 2 JetpackAPI
```

## Optional email authentication

Set `JETPACK_EMAIL_AUTH=1` and `JETPACK_AUTH_ORIGIN` to one exact HTTPS origin: `https://localhost` or `https://127.0.0.1` with an optional port, or exactly `https://staging.jetpack.bobvoorneveld.nl`. No trailing slash. This does not change the loopback listener or provide HTTPS termination. Browser use requires a trusted same-origin HTTPS frontend. Missing or invalid settings disable cookie access and return 503 for auth mutations. The existing bearer lookup remains independent.

Every auth POST needs the configured Origin and `X-Jetpack-CSRF: 1`. POST `/v1/auth/login` with JSON `email` and `password`; success sets an eight-hour Secure, HttpOnly, SameSite=Strict cookie. GET `/v1/me` accepts that cookie. POST `/v1/auth/logout` revokes only the supplied user session and clears the cookie. Only the binary SHA-256 digest of the random token is stored. Device sessions are never accepted as user identities. Pairing requires the same enabled browser configuration. The two-connection PostgresNIO pool uses a two-second cancellation timer for pool waits, not a hard network deadline.

### First sign-in

Provision outside the API with a separate role. For an existing `public.users` UUID, bind the UUID, trimmed lowercase email and a fresh salted Argon2id v19 PHC string to this statement. Generate the temporary password and hash privately; never send plaintext to SQL. No signup endpoint exists.

```sql
INSERT INTO public.email_credentials
    (user_id, email, password_hash, must_change_password, temporary_expires_at)
VALUES ($1, $2, $3, true, now() + interval '1 hour');
```

The application role needs SELECT on `public.email_credentials` and `public.sessions`, UPDATE of `password_hash`, `must_change_password`, `temporary_expires_at` on credentials, INSERT of `token_digest`, `user_id`, `expires_at` and UPDATE of `revoked_at` on sessions. Do not grant provisioning or DDL rights.

Only a verified, unexpired temporary login returns 403 JSON `{"mustChangePassword":true}` without a cookie. POST `/v1/auth/change-password` with JSON `email`, `password` (temporary) and `newPassword` (different, at least 15 characters). Login and change share the same Origin and CSRF checks and per-process limits (5 attempts per normalized email and 30 total per minute). Invalid, expired or reused credentials return 401; an invalid replacement after verification returns 400. A successful change atomically replaces the hash (Argon2id, 64 MiB, three passes, one lane, random 16-byte salt), clears the flag and expiry and revokes all that user's sessions, including device sessions. The 204 response grants no session; log in again. Ordinary credentials have `must_change_password=false` and NULL expiry.

The smoke test also exercises API restarts, disabled configuration, isolated logout, temporary password expiry, concurrent changes and failed revocation using only synthetic credentials. It sends HTTP cookies manually; it is not a browser or reverse-proxy test.

## Optional passkeys

In addition to email auth, set `JETPACK_WEBAUTHN_PYTHON` to an absolute, trusted venv Python path with `infra/requirements-passkey.txt` installed. Keep the SwiftPM `JetpackAPI_JetpackAPI.resources` directory beside the binary. The verifier runs `verify.py` with isolated Python, a cleared environment, JSON pipes and a four-second alarm, backed by an independent five-second supervisor deadline. Missing verifier resources return 503 without terminating the API. Do not copy the binary alone. Use a DNS RP (localhost for tests), not an IP address: an IP email-auth origin keeps password recovery available but all passkey endpoints return 503. This is a single-process service: pending ceremonies live in memory (448 login slots plus 64 reserved enrollment slots) and expire after 120 seconds or restart. Public login options have an independent global budget of 30 per rolling minute. At most one verifier runs, with no waiting queue; overload returns 429 and consumes the submitted ceremony, so request fresh options. These application bounds do not replace proxy connection/body/rate limits, whose deployed configuration is not verified here.

With database CONNECT already granted, the combined application grants after migration 004 are (replace `jetpack_api` with the application role):

```sql
GRANT USAGE ON SCHEMA public TO jetpack_api;
GRANT SELECT ON public.sessions, public.email_credentials, public.passkeys TO jetpack_api;
GRANT INSERT (token_digest, user_id, expires_at), UPDATE (revoked_at) ON public.sessions TO jetpack_api;
GRANT UPDATE (password_hash, must_change_password, temporary_expires_at) ON public.email_credentials TO jetpack_api;
GRANT INSERT (credential_id, user_id, public_key, sign_count), UPDATE (sign_count) ON public.passkeys TO jetpack_api;
```

All four JSON POSTs under `/v1/auth/passkey` require the same exact Origin and `X-Jetpack-CSRF: 1` as password login. Use same-origin cookies. `register/options` takes `{"password":"…"}` and requires an active user cookie plus current non-temporary password. `login/options` takes `{}` and sets a short-lived HttpOnly `__Host-jetpack-challenge` cookie, replacing the previous login ceremony cookie. Each returns `{options, challengeId}`. Use the standard WebAuthn JSON conversion helpers for creation/request options and credential serialization. `register/verify` and `login/verify` take `{credential, challengeId}`. Registration requires that same still-active session. Login requires the matching browser cookie and discoverable user handle. Both require UV and return 204 on success; only login issues the normal session cookie. Registration offers ES256. A consumed challenge cannot be retried; request new options. Password login remains available.

## Hosted pairing (P4)

Apply 005 once after 004. Keep the existing application grants above and add:

```sql
GRANT SELECT, INSERT, UPDATE (state, code, secret_digest, account, approval, nonce, comparison, accepted, failures)
    ON public.pairing TO jetpack_api;
GRANT SELECT, INSERT, DELETE ON public.pairing_attempts TO jetpack_api;
GRANT SELECT, INSERT (user_id, public_key, name, model), UPDATE (revoked_at) ON public.devices TO jetpack_api;
```

See the [P4 protocol](../../docs/pairing/README.md) for POST routes, payloads, signing bytes and errors. Set the email auth configuration above. **Only expose via a trusted same-origin TLS gateway** that overwrites `X-Real-IP` with one IPv4 or IPv6 address, rejects ambiguous credentials and never logs headers, bodies, query strings or request paths. Keep the backend loopback-only. Do not log bound SQL parameters. The gateway must never publish `POST /internal/pairing/invalid`: internally send only the source IP and an empty body when rejecting nonempty Authorization before proxying. It uses the same durable invalid-device budget as an incorrect pairing secret; do not intercept and count backend 401s again.

- Browser: use the user session cookie, `X-Jetpack-CSRF: 1` and `X-Jetpack-Account` equal to the UUID returned by `/v1/me`. The UUID only constrains a live locked session; it is not a credential. Require exact configured Origin on mutations. Same-origin GET may omit Origin. Fetch metadata, if present, must say `same-origin`.
- Device: do not send cookies, account or CSRF. Creation is anonymous; use `Authorization: Pairing <deviceSecret>` only for device status, confirmation and cancellation. Supply JSON up to 4096 bytes; labels must be nonblank, at most 128 UTF-8 bytes and free of control/format characters. Use libsodium Ed25519 detached signing. No pairing endpoint issues sync access.
- `GET /v1/devices` returns `{"devices":[{"deviceId":"…","fingerprint":"…","name":"…","model":"…"}]}` for active enrollments only. Pre-005 rows without verified keys remain stored but are not P4 enrollments. `DELETE /v1/devices/{deviceId}` returns 204, revokes linked sessions and closes outstanding invitations in one transaction. Re-pairing requires a new invitation.

For this small service a transaction advisory lock serializes P4 operations across API processes, including rolling budget checks. Keep PostgreSQL's default READ COMMITTED isolation. Closed records retain terminal status but not secret digests or challenge proofs. Expiry cleanup runs on pairing traffic; budget keys are hashed and stale attempts are removed on budget checks. Plan retention for terminal rows before production. Additional services writing these tables must coordinate locking and check revocation.

The invalid-device limit counts failures, not all device traffic. Gateway rejections and mixed principals debit the source directly. On device routes a syntactically valid request and invitation ID are required before checking the secret; malformed payloads get 400 without testing the credential. An unknown ID or wrong secret debits the same source budget (five 401s per rolling minute, then 429 with `Retry-After`). A rejected confirmation for an approved invitation also consumes a proof attempt unless already source-throttled. Correctly authenticated devices remain able to cancel regardless of either failure budget. Valid credentials do not reset those budgets.

The four-second admission timer covers pool acquisition and BEGIN only. After admission, PostgreSQL bounds individual statements to two seconds; there is no independent application timer racing COMMIT. A known storage failure or explicit database rejection returns 503. A lost COMMIT acknowledgement returns 504 `{"error":"outcome_unknown"}`. Reconcile enrollment or unlink through authenticated inventory after 504 or a lost response; never assume rollback or blindly retry. Authorization and invitation deadlines are checked at the transition under lock, not when a receipt reaches the caller.

`JETPACK_P4_ONLY=1 python3 -B infra/smoke.py` runs the focused disposable fixture after building; ordinary smoke includes it. Tests use synthetic software keys, not a physical button, browser or deployed gateway.

## Device access (P3, #29)

Apply 006 after 005 and add these grants to the P4 application role:

```sql
GRANT SELECT, INSERT, DELETE ON public.device_challenges TO jetpack_api;
GRANT INSERT (device_id) ON public.sessions TO jetpack_api;
```

Use the same trusted TLS gateway, overwritten single `X-Real-IP`, enabled auth configuration and exact `JETPACK_AUTH_ORIGIN` as P4. Both POSTs are anonymous at the gateway. Send only the listed fields as JSON strings (4096-byte maximum); no Authorization, Cookie, Origin, Sec-Fetch-Site, X-Jetpack-Account or X-Jetpack-CSRF, even empty. Never log bodies, signatures or tokens. Binary fields use canonical padded standard Base64. Times are integer Unix seconds.

1. POST `/v1/devices/challenge` with `{"fingerprint":"…"}` (SHA-256 of the enrolled 32-byte Ed25519 public key). HTTP 200 returns `{nonce, audience, expiresAt}`. The random 32-byte nonce is valid for up to 60 seconds. Check the audience against the device's trusted HTTPS origin and use the local key fingerprint. Sign the concatenation of ASCII `jetpack:p3:device-access:v1`, one zero byte, ASCII audience without trailing slash, one zero byte, raw fingerprint, raw nonce and unsigned 64-bit big-endian `expiresAt`. Use single-part Ed25519 detached signing, never the P4 acceptance context.
2. POST `/v1/devices/token` with `{"nonce":"…","signature":"…"}` (64-byte signature). HTTP 200 returns exactly `{token, expiresAt, deviceId}` without a cookie. `token` is a string of 32 random bytes in **unpadded** standard Base64; `expiresAt` is the integer Unix expiry in seconds; `deviceId` is the uppercase, hyphenated UUID string from the P4 enrollment receipt. Store the token privately; only SHA-256 of the exact token text is persisted. The device session lasts up to 15 minutes. It cannot authorize `/v1/me` or user operations. Mission uploads and the separate device discovery read use this bearer. Unlink revokes device sessions; each consumer must check session expiration, revocation and active owner/device binding on every request.

Only P3 success identifies the enrollment: `deviceId` comes from the locked, active device row and matches the new session's `device_id`. It is not a user ID, request parameter or credential. Fresh sessions retain it; re-enrolling even the same key creates a different UUID. Never infer continuity from the fingerprint. If the ID is absent, invalid or changed, do not reuse private caches or resume an upload as the previous enrollment. Token-only clients that ignore extra fields still work; update strict two-field decoders before rollout. This source contract does not establish deployment or device support.

A well-formed, admitted proof spends its matching nonce even on signature failure. PostgreSQL pins the enrollment, owner, fingerprint, audience and deadline. Verification uses libsodium under the shared P4 transaction lock and a device row lock; the deadline is checked again after the session write. Expired challenges are removed on challenge traffic. Request a fresh challenge after denial or an uncertain result. Invalid input/source returns 400; mixed principals, unknown or revoked enrollment, invalid, expired or replayed proofs return 401. This exposes enrollment status to someone who knows a fingerprint, not account details. Each route admits ten well-formed requests per source per rolling minute; challenge issuance also limits each fingerprint to ten. Excess returns 429 with `Retry-After`. P4 storage and uncertain-commit errors apply.

After building, `JETPACK_P3_ONLY=1 python3 -B infra/smoke.py` runs the disposable P4 enrollment through P3 exchange and unlink, including simultaneous replay, wrong proofs, expiry during a delayed insert, scope and rate limits. It checks the token digest, expiry, owner and enrollment together, token-only reads, denial without identifiers and same-key re-enrollment to another owner. Ordinary smoke includes these tests. This is local HTTP with synthetic keys and TLS PostgreSQL, not gateway or hardware verification.

## Owner-scoped sync authorization (#30)

`PostgresClient.withSyncAccess` is an internal transaction gate, not a route. It derives the owner and optional device from the opaque session token. `expectedOwner` is an additional constraint, not a credential; pass nil only when there is no target owner to compare. The gate locks the active session and, for devices, its matching non-revoked P4 enrollment. It checks expiry after locking and rechecks authorization before returning from the transaction. Denial returns nil; a lost grant rolls back work. Storage and uncertain commit errors propagate. The existing user-only routes are unchanged.

Only an enrolled device can upload a Mission for its own device ID. Both users and devices may sync their owner's discoveries. Historic tracks, deletion and account management require user sessions. These checks do not replace route-specific credential, CSRF or origin checks.

The device route below additionally requires a device session. There is no separate discovery store. For #20–22, run all reads and writes on the closure's connection, bind `scope.owner` in every query and `scope.device` for device uploads, including conflicts and retries. Never authorize an existing Mission by its request ID alone. Do not retain the scope or perform external side effects inside the transaction.

Ordinary smoke runs a filtered Swift integration test against its disposable TLS database with the application grants, two synthetic owners, multiple devices, revocation and expiry during a write. To run this fixture and the Mission upload checks use `JETPACK_SYNC_ONLY=1 python3 -B infra/smoke.py` from the test environment above. Standalone `swift test -j 2` exercises the policy and skips the database fixture.

## Original Missions (#20)

Apply 007 once after 006 and add only these Mission grants:

```sql
GRANT SELECT, INSERT ON public.missions TO jetpack_api;
```

`PostgresClient.saveMission` validates a complete [JPMF 1.0 file](../../docs/mission/README.md) and inserts the exact `bytea` and metadata in one scoped transaction. The supplied device ID only constrains authorization. The locked session supplies both stored identities. A collision within that owner inserts nothing, even for a sibling device. `history` loads one original by UUID and decodes it again for a matching user session only. Never log bound values or raw database diagnostics. The upload routes below share this insert; no discovery calculation runs here.

`swift test -j 2 --filter mission` exercises synthetic binary fixtures. Ordinary smoke and `JETPACK_SYNC_ONLY=1 python3 -B infra/smoke.py` also check fresh and populated migrations, byte-for-byte reload through a new client, collisions, access isolation and rollback when the session expires after insertion. Use the disposable environment above, never a deployed database.

## Saved Missions (#36, #7)

Enable email authentication and use the [same-origin TLS gateway](../../infra/staging/README.md#saved-missions-36-7).
As for device inventory, send the browser session cookie, `X-Jetpack-CSRF: 1` and
`X-Jetpack-Account: <current account UUID>` from `/v1/me`. If present, `Origin`
must match the configured origin and `Sec-Fetch-Site` must be `same-origin`.
No Authorization header, device session, query string or trailing slash.

- `GET /v1/missions` returns `{accountId, missions: [{id, startUtcMs, durationMs, fixCount}]}`.
  The index uses metadata committed with finalized originals, newest start first
  (UUID ascending for ties). Times are milliseconds; duration includes pauses.
  No Missions means an empty array, not demo data.
  Both reads exclude only the historical upload probe matching **all three**:
  UUID `12345678-1234-4234-8234-123456789abc`, 294 bytes and SHA-256
  `aff7ca1d55e6567c07fcbf91218a3dd550e88c345e4fa1a8c614ea5d497341be`.
  Its detail returns 404. Original storage and upload receipts are unchanged.
- `GET /v1/missions/<UUID>` decodes the stored JPMF and returns `{accountId, id, segments}`.
  Each nonempty segment is an ordered array of `[longitude, latitude]` in degrees.
  Preserve tied fixes and single points. Join neither pauses nor separate Missions.
  No fixes means `segments: []`.

Responses use `Cache-Control: no-store`. UUIDs use the same uppercase representation
as `/v1/me`. Discard results if the current account has changed. Missing or stale
credentials return 401; missing and other owners' originals return the same 404.
Storage or decoder failure returns 503, not an empty success. No migration or
additional grants. Do not log paths, credentials, query parameters or tracks.

After building, `JETPACK_UPLOAD_ONLY=1 python3 -B infra/smoke.py` also checks these
reads before and after finalization, account isolation, ordering and exact paused
coordinates. For HTTPS upload and readback run `python3 -B infra/staging/device_chain.py`
from the repository root in the test environment with nginx installed.

## Device discoveries (#66, #22)

Send a literal `GET /v1/device/discoveries` with the P3 `Authorization: Bearer <token>`
over HTTPS, without cookies, Origin, Sec-Fetch-Site, account or CSRF headers.
The API requires a live enrolled device and `syncDiscoveries`, not a user session.
It rechecks authorization before the transaction returns. One owner-scoped query
reads all finalized originals (including sibling devices), excluding only the
exact historical probe described above. No open uploads, track data or owner IDs
appear in the response. No migration or additional grants are required.

HTTP 200 is `application/octet-stream`, `Cache-Control: no-store`. In order:

- ASCII `JPD1`, UInt64 generation, UInt32 Spark count, UInt32 Sector count.
- Sparks then Sectors, each a unique set strictly ascending by signed `(q, r)`;
  each pair is Int32 q then Int32 r. All integers are little-endian.
- Raw 32-byte SHA-256 of all preceding bytes. Authenticate with TLS, not this digest.

Generation is one plus the visible finalized Mission count, including overlapping
or empty Missions. This assumes append-only storage and unchanged grid semantics.
A generation is **not** an owner identifier. Never reuse a snapshot or compare
versions across enrollments, restores or account changes. A future delete/edit or
reprojection needs a new revision scheme. Reject missing, corrupt, stale or
partial responses without replacing the last valid map for this enrollment.

The API replays each Mission separately, breaking on segment changes. It compiles
[the iOS JetGrid source](../ios/Core/JetGrid/Grid.swift) through a relative symlink;
keep that path available when building. Both layers use inclusive segment clipping.
401 means unauthorized. Either layer above 4096 cells returns 422 without a map.
Storage, decoding or replay budget failure returns 503, never an empty replacement.
Replay checks a seven-second budget between segments of work, not a hard HTTP deadline.

`swift test -j 2 --filter discovery` checks geometry, capacity and wire bytes.
After building, run `JETPACK_UPLOAD_ONLY=1 python3 -B infra/smoke.py` and the
[TLS device chain](../../infra/staging/README.md#device-discoveries-66-22).
These tests use synthetic data, not physical hardware.

## Incremental Mission upload (#21)

Apply [008](infra/migrations/008_mission_chunks.sql) once after 007 and grant the application role:

```sql
GRANT SELECT, INSERT, DELETE ON public.mission_chunks TO jetpack_api;
```

See the [wire contract and retry rules](../../docs/mission/README.md#incremental-upload-21) for `POST /v1/missions/append` and `POST /v1/missions/finalize`. Both authenticate before collecting a bounded body, then acquire fresh #30 authorization for the same owner and device. A transaction-scoped PostgreSQL advisory lock serializes changes per enrollment, including the first chunk and the open-file limit. Finalization runs inside the same transaction as the original insert, partial cleanup and access recheck. The API returns success only after commit. Unlink denies further access but does not erase originals or partials. Hard device deletion cascades to both. Resolve abandoned or invalid partials under a separate retention policy before production; no automatic cleanup is implemented.

After building, run `JETPACK_UPLOAD_ONLY=1 python3 -B infra/smoke.py` in the test environment above. Ordinary smoke includes this real loopback HTTP and disposable TLS PostgreSQL fixture with synthetic enrolled sessions. It checks interruption, concurrent retries, limits, authorization before body collection, owner/device isolation, invalid recordings, exact paused originals, expiry rollback during cleanup and lost final receipts. P3 exchange is tested separately.

Still required: gateway HTTPS routing with matching limits, timeouts, admission/rate controls and no logging of credentials, headers, bodies or SQL parameters; firmware durable recording, stable chunk checkpoints, Wi-Fi retries and receipt verification. The independent authenticated Bluetooth upload action must send pending real recordings only, never GPX replay, and must not trigger map download. The API cannot infer recording provenance from JPMF bytes. Hardware, deployment and end-to-end transfer are not verified here.

## Full-chain browser verification

After `npm ci && npm run build` in `apps/web` and the API build above, run from `apps/api`:

```sh
JETPACK_TEST_PORT=28136 JETPACK_BROWSER_TEST=1 python3 -B infra/smoke.py
```

Use the same passkey-test venv Python as the ordinary smoke suite. This separate mode owns a fresh TLS PostgreSQL fixture and local API, serves the real built web app through a job-owned HTTPS proxy on a random loopback port, and runs `apps/web/integration/passkey.mjs`. It tests password login, discoverable virtual-authenticator enrollment, logout and old-cookie rejection, passkey login, reload and `/v1/me` with the original account UUID; it checks the real PostgreSQL credential and revoked session. `/v1` responses are never mocked. External map tiles are blocked. Only the ephemeral certificate's SPKI is allowlisted in an isolated Chromium process; no host CA is installed and browser web security stays enabled. This does not test a deployed proxy or a physical authenticator.

Password fallback remains enabled. Credential list/revoke UI, lost-authenticator recovery and physical/platform authenticator acceptance remain follow-up lifecycle work; do not disable passwords based on this test.

## Design constraints (not implemented)

- Start with one private user. Isolate each user's data from day one.
- Sync incremental batches during recording and perform a final sync when recording stops. Retrying either step must not duplicate data.
- The server is authoritative. It must recompute discoveries from original tracks using the same Swift JetGrid logic as the iOS app.