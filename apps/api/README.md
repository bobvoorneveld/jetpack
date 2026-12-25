# Jetpack API

Hummingbird listens on `127.0.0.1:18080`. `GET /health` checks process liveness, not database readiness. `GET /v1/me` accepts an opaque `Authorization: Bearer …` and returns only the authenticated user's UUID as JSON. Missing configuration, lookup errors, unknown, device, expired and revoked sessions return 401. Identity responses use `Cache-Control: no-store`.

## Verify from apps/api

Use Swift 6.1, Python 3.11+ with a disposable virtual environment, Linux with `libargon2.so.1` and the system CA bundle, local Docker Engine via `/var/run/docker.sock`, and a free loopback port (`JETPACK_TEST_PORT`, default 28135). The smoke harness refuses staging port 18080.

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
# Switch PGUSER and PGPASSWORD to the application credentials.
swift run -j 2 JetpackAPI
```

## Optional email authentication

Set `JETPACK_EMAIL_AUTH=1` and `JETPACK_AUTH_ORIGIN` to one exact HTTPS origin: `https://localhost` or `https://127.0.0.1` with an optional port, or exactly `https://staging.jetpack.bobvoorneveld.nl`. No trailing slash. This does not change the loopback listener or provide HTTPS termination. Browser use requires a trusted same-origin HTTPS frontend. Missing or invalid settings disable cookie access and return 503 for auth mutations. The existing bearer lookup remains independent.

Every auth POST needs the configured Origin and `X-Jetpack-CSRF: 1`. POST `/v1/auth/login` with JSON `email` and `password`; success sets an eight-hour Secure, HttpOnly, SameSite=Strict cookie. GET `/v1/me` accepts that cookie. POST `/v1/auth/logout` revokes only the supplied user session and clears the cookie. Only the binary SHA-256 digest of the random token is stored. Device sessions are never accepted as user identities. Persistent pairing is separate. The two-connection PostgresNIO pool uses a two-second cancellation timer for pool waits, not a hard network deadline.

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