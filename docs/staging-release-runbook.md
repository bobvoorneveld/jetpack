# Staging release and restore runbook — issue #50

Refs #50, #36, #66 and #91. **Draft for maintainer review; not deployment authorization.**

## Release boundary and stop conditions

This runbook covers one approved, merged API/web revision on the existing staging
service. It does not authorize changes to shared nginx, service units, firewall,
credentials, existing databases or paid resources. A designated operator must
approve the concrete target, backup, migration and rollback plan before execution.
Do not paste credentials, cookie jars, database rows or raw logs into GitHub.

Release the matching web, API and [staging gateway](../infra/staging/README.md)
together. Use only synthetic accounts and recordings for acceptance. The dashboard
reads the signed-in owner's finalized Missions; enrolled devices fetch a separate
discovery snapshot. Neither a restored foreign key nor gateway admission proves
API isolation. Require §7 for hosted pairing. The historical rehearsal in §6
covers 001–004 only, not 005–008, gateway behavior or live staging.

The rehearsal below used read-only, unpublished migration inputs from the
`feat/35-api` worktree, whose HEAD was
`ecbe4d3bc9868b6d17c03103ce2624039db94461`. These files were staged, not part of
that commit. The reviewed web baseline was PR #57 at
`8ba1d6750993d63cd4ce158ad99e7a95225d68ad`. Neither identifier is an approved
combined release. Before use, replace these inputs with a merged release SHA,
compare every migration checksum below, and repeat integration/restore acceptance
if the schema or adapter contract changed. Do not deploy from a dirty worktree.

Stop if any of the following is unresolved:

- Exact merged SHA, independent review, applicable CI and combined API/web tests
  are missing. Absent checks are not passing checks.
- Authentication/security/migration approval or shared-infrastructure approval is
  missing. This document and a desired staging update are not those approvals.
- Session expiry/revocation does not clear private browser state, passkey recovery
  has not been verified on the same account UUID, or browser tests replace the API
  with mocked replies. Keep password recovery available.
- The maintenance rollback in §5 is unvalidated or unapproved, migration history
  is uncertain, or the approved recovery plan's backup requirements are unmet.
- TLS, server-side data authorization or two-account acceptance fails. `/health`
  proves process liveness only; it is not database or authorization readiness.

## 1. Prepare immutable artifacts, without touching staging

Integrate and retest the selected merged SHA in the clean primary Mac checkout
`~/Projects/Jetpack` before deployment. Never release from a temporary worktree.
Preserve `apps/api/Sources/JetpackAPI/Grid.swift` as a relative symlink to
[the shared JetGrid source](../apps/ios/Core/JetGrid/Grid.swift) from that SHA
in every test and build context. An API-only source copy is insufficient.
Record the SHA, migration
checksums, dependency lockfiles, platform/toolchain and artifact hashes in a
sanitized release record. Never mix web assets and API from different candidates.
Use trusted tools/browsers and an isolated scratch root. Build owners coordinate
the shared two-job Swift/Arduino limit. No Swift/Arduino build was run for this
runbook.

The release owner must already have run the component and combined tests described
in `AGENTS.md` and the merged component READMEs: API unit/build/disposable smoke,
web typecheck/build/serial browser suite, and a real disposable browser→API→database
flow. Record actual results separately from virtual-authenticator/manual results.

Stage a new, non-served release directory; do not overwrite the running release:

```sh
# RELEASE is a clean, trusted merged checkout; ARTIFACT is a new non-served directory.
# Build steps belong to the designated build owner, not to this rehearsal.
install -m 0755 "$API_BUILD/JetpackAPI" "$ARTIFACT/JetpackAPI"
cp -a "$API_BUILD/JetpackAPI_JetpackAPI.resources" "$ARTIFACT/"
python3 -m venv "$ARTIFACT/passkey-venv"
"$ARTIFACT/passkey-venv/bin/python" -m pip install \
  -r "$RELEASE/apps/api/infra/requirements-passkey.txt"
"$ARTIFACT/passkey-venv/bin/python" -I -c \
  'from webauthn import verify_registration_response, verify_authentication_response; from webauthn.helpers import base64url_to_bytes; from webauthn.helpers.cose import COSEAlgorithmIdentifier'
cp -a "$WEB_BUILD/dist" "$ARTIFACT/web"
```

Pre-create `ARTIFACT` with a restricted owner. Confirm the resources directory
actually contains `verify.py` at the bundle layout expected by the tested binary;
copying the executable alone is insufficient. Verify the trusted Python version
and installed dependency set match the tested artifact. Do not mutate this venv
under a running release. The service account needs read/execute, not write access,
to the binary, verifier, Python and web assets. Do not place backups, certificates,
configuration or private data in the public web root. Package no demo map.

## 2. Database roles, verified TLS and migrations exactly once

Obtain the target name, certificate DNS name, trusted CA and connection parameters
through the approved secret mechanism; do not read/copy another worktree's runtime
configuration. Inject secrets into the process environment or a protected passfile,
never command-line URLs or checked-in files. Keep shell tracing off. Use a migration
identity that owns the application's objects and a separate non-owner application
login. Provisioning identities/accounts is a third, offline privileged task.

For libpq tools set `PGHOST`, `PGPORT`, `PGDATABASE`, `PGUSER`, `PGSSLROOTCERT`
and `PGSSLMODE=verify-full` explicitly. A loopback SSH tunnel still needs the actual
certificate name (`PGHOST`) plus an approved transport address; never change to
`require`, disable verification or accept an unrelated self-signed certificate.
The Swift API uses the matching connection parameters and always verifies TLS;
it does not use `PGSSLMODE` as a plaintext override.

```sh
# Parameters/secrets have been injected for the intended approved target.
PGSSLMODE=verify-full psql -X -v ON_ERROR_STOP=1 -c \
  'SELECT ssl FROM pg_stat_ssl WHERE pid = pg_backend_pid();'
# Require exactly true. Verify wrong-CA and wrong-hostname connections fail in
# the isolated acceptance environment, not by changing the live service config.
```

The database must be private, with approved network rules and encrypted client
connections enforced server-side (for example reviewed `hostssl`/reject rules).
A successful verify-full client connection alone does not establish that plaintext
connections are forbidden. Do not edit shared networking/pg_hba as part of this
runbook without explicit approval.

Before migration: restrict writers; take and verify an encrypted backup (§5); record
the current schema and release. Assign one operator. Inspect the migration
history and checksums from the release record. These numbered scripts are **not
idempotent** and no migration-history runner is currently supplied. Never blindly
rerun them on every service start. Apply only scripts known to be unapplied, in
order, using the migration role. Each script contains its own transaction; do not
wrap them in an extra `psql --single-transaction`. Record each successful
filename/checksum and database target in the controlled release record. On a lost
connection or ambiguous result, inspect schema/history before retrying; stop rather
than inventing an applied state. Do not add a new ledger/migration framework here.

```sh
# Run only on an approved target where each listed script is confirmed unapplied.
PGSSLMODE=verify-full psql -X -v ON_ERROR_STOP=1 -f "$RELEASE/apps/api/infra/migrations/001_identity.sql"
PGSSLMODE=verify-full psql -X -v ON_ERROR_STOP=1 -f "$RELEASE/apps/api/infra/migrations/002_email_credentials.sql"
PGSSLMODE=verify-full psql -X -v ON_ERROR_STOP=1 -f "$RELEASE/apps/api/infra/migrations/003_temporary_credentials.sql"
PGSSLMODE=verify-full psql -X -v ON_ERROR_STOP=1 -f "$RELEASE/apps/api/infra/migrations/004_passkeys.sql"
```

An authorized database owner establishes the following role boundary. Names here
are examples, not existing deployed identities; confirm actual names and ownership
before granting/revoking. The migration role must own migrated tables but the app
must not inherit it, be superuser or hold database/schema CREATE, role-management,
replication or provisioning privileges. Check memberships and existing/default
privileges: a narrow GRANT list does not remove previously inherited privileges.
Revoking PUBLIC access can affect other applications on a shared database: use a
**dedicated** approved database, never apply these commands indiscriminately.

```sql
-- Database owner, on a dedicated database only:
REVOKE ALL ON DATABASE jetpack FROM PUBLIC;
GRANT CONNECT ON DATABASE jetpack TO jetpack_migrator, jetpack_api;
-- As the owner of the public schema, not the table migrator:
REVOKE ALL ON SCHEMA public FROM PUBLIC;
GRANT USAGE, CREATE ON SCHEMA public TO jetpack_migrator;
GRANT USAGE ON SCHEMA public TO jetpack_api;

-- Object owner, after migrations 001–004:
GRANT SELECT ON public.sessions, public.email_credentials, public.passkeys TO jetpack_api;
GRANT INSERT (token_digest, user_id, expires_at), UPDATE (revoked_at)
  ON public.sessions TO jetpack_api;
GRANT UPDATE (password_hash, must_change_password, temporary_expires_at)
  ON public.email_credentials TO jetpack_api;
GRANT INSERT (credential_id, user_id, public_key, sign_count), UPDATE (sign_count)
  ON public.passkeys TO jetpack_api;
```

These examples cover only the 001–004 identity baseline. Verify 005 and its grants
as in §7, then 006–008 and their incremental grants in the [API guide](../apps/api/README.md)
before enabling device access and Mission sync. The two read features require no
additional migration or grant. Preserve existing accounts, credentials and originals.
Do not grant all-table writes to make a failing deployment work. Provision users
and Argon2id temporary credentials separately using approved tooling; never put a
plaintext password in SQL or logs. The app role can read all session/credential rows
needed by this adapter: there is no per-user database login or demonstrated RLS.
API query scoping and authorization require independent two-account tests.

## 3. Same-origin service contract and private data

Inject the approved database parameters and set `JETPACK_EMAIL_AUTH=1`,
`JETPACK_AUTH_ORIGIN=https://staging.jetpack.bobvoorneveld.nl` (exact origin, no
trailing slash), and `JETPACK_WEBAUTHN_PYTHON` to the new artifact's absolute trusted
venv Python path. Check these settings against the final merged README; they are
not an instruction to copy existing secrets. Keep one API process for this
in-memory ceremony implementation; pending challenges expire on restart and must
be retried, not replayed. Keep the loopback API listener nonpublic.

An authorized infrastructure operator must verify, not assume:

- Trusted HTTPS terminates on the intended DNS origin; the Vue frontend and `/v1`
  API use that same origin. Do not allow arbitrary origins or
  broad CORS as a workaround. Secure cookies must remain Secure/HttpOnly/
  SameSite=Strict; host-bound cookies must not gain a Domain attribute.
- Auth POSTs retain exact Origin checking and require `X-Jetpack-CSRF: 1`.
  No account tokens go into local/session storage, URLs or hardware. Check missing
  header, wrong origin, replay, expired challenges and revoked sessions fail closed.
- [Mission reads](../apps/api/README.md#saved-missions-36-7): `GET /v1/missions`
  and `GET /v1/missions/<UUID>` require a live user session cookie,
  `X-Jetpack-Account` matching the UUID from `/v1/me` and `X-Jetpack-CSRF: 1`.
  Reject Authorization and device sessions. Enforce ownership in the API.
- [Device discoveries](../apps/api/README.md#device-discoveries-66-22):
  `GET /v1/device/discoveries` requires a P3 `Authorization: Bearer <token>`
  for a live enrollment with `syncDiscoveries`. Reject cookies, Origin,
  Sec-Fetch-Site, account and CSRF headers. Return owner-scoped JPD1, not tracks.
  Keep bearer-only `POST /v1/missions/append` and `POST /v1/missions/finalize`
  separate from browser reads; verify upload authorization independently.
- Allow only literal methods and paths, no query strings, aliases or trailing
  slashes on these routes. Disable their access logs, caching and private response
  spooling to disk. Require `Cache-Control: no-store` even on HTTPS errors.
  Never substitute static data, the SPA or an empty success for an outage.
- Proxy/public auth rate limits exist, and request bodies, passwords, cookies,
  codes and proofs are not logged. Rate-limit changes require infrastructure
  approval and are not implemented here.

Before cutover, independently review, render and validate [gateway.conf.in](../infra/staging/gateway.conf.in)
and [rollback.conf.in](../infra/staging/rollback.conf.in) separately as mutually
exclusive HTTP-context includes. Stop on unresolved tokens, duplicate declarations
or changes to other sites. Obtain explicit maintainer approval for replacing only
the Jetpack staging site's two server blocks, its five zones and status-only log
format, log path/retention, ownership/modes, rates/timeouts, shared nginx validation
and reload window, including maintenance downtime and rollback reload. Separately
approve API binary, service, environment and database changes. Merge is not approval.

After §4 and cutover approval, only the authorized operator may install the reviewed
site replacement, validate the combined nginx configuration and reload on success.
Record the exact approved operations beforehand and the served SHA afterward.
Repeat same-origin acceptance with synthetic accounts; confirm trusted TLS, IPv4
and IPv6, ACME, redirects, safe logging and actual limits. On failure use §5.

## 4. Isolated acceptance matrix — required before exposure

Use a job-owned disposable database, synthetic accounts A/B, a distinct loopback
API port (never staging 18080), an isolated browser profile and a trusted local TLS
origin supported by the final API. Do not use any existing user's account. Tests
must reach the real candidate API/database and the actual protected-data gateway;
mocked HTTP success replies are not integration evidence.

| Check | Required result |
| --- | --- |
| Fresh DB; restart API | migrations/grants valid; both synthetic identities persist |
| Login A and B in separate contexts | stable distinct UUIDs from `/v1/me`; no cross-account state |
| Missing/expired/revoked/device session | `/v1/me` and Mission reads deny; rendered private state clears |
| Forced owner A parameters with B session | reads/writes deny rather than returning/mutating A's data |
| Retired paths listed in §5, guest and signed in | 404 with no-store; no fallback even during outage |
| Finalize A's paused upload and retry | one index entry for A, segmented detail without pause bridges; B sees no entry and detail returns 404; stale account returns 401 |
| Device discovery before and after finalize | exact empty then updated JPD1 for A, unchanged on retry; B isolated; revoked device denied |
| Historical probe exclusion | exclude only the exact API-documented UUID, length and digest match from index, detail, discoveries and Galaxy; retain originals |
| Backend failure after successful reads | no cached data or demo; do not replace a valid device map with an error |
| Supported passkey browser | verified-session + password enrollment, logout, login, same UUID |
| Wrong origin, missing CSRF, challenge expiry/replay | fail closed; no cookie/session issued |
| Restart during pending ceremony | retry with new options; previous challenge unusable |
| Logout A | A cookie cleared/server session revoked; B remains valid |
| Temporary password replacement/recovery | old password unusable, session revocation, fresh login required |
| Unsupported browser | password remains available; no unsafe WebAuthn fallback |
| Database wrong hostname/CA | verified connection fails; service does not downgrade TLS |

Require the isolated gateway suite including maintenance, the device chain and
the browser chain described in the staging and API guides. Hardware, physical
passkeys and real recording remain separate manual acceptance.

## 5. Maintenance rollback and separate database recovery

Keep the previous site and artifact reference privately for comparison only.
Never reinstall them: they may expose retired demo data. On failed acceptance,
replace only the Jetpack include with the reviewed maintenance template, validate
the combined configuration and reload only as authorized. Preserve HTTP ACME and
the fixed-host HTTPS redirect. Verify HTTPS with and without a synthetic session:
`/universe.json`, `/private/universe.json` and `/_session` return 404 with
`Cache-Control: no-store`; `/` and `/v1/me` return 503. Site logging is off.
Stay in maintenance until a corrected release is approved. Do not restart or
revert the API or database as part of this gateway rollback.

Real backup/cutover is not authorized by this rehearsal. The approved operator must
choose private backup storage, encryption key recipient, retention and restore
target; credentials/dumps must never be in a checkout, issue, artifact server or
web root. Require a fresh restore rehearsal after migration changes. With approved
parameters and an installed trusted encryption tool, the backup shape is:

```sh
# Dedicated backup identity and PG* parameters injected; tracing off.
set -o pipefail
umask 077
PGSSLMODE=verify-full pg_dump --format=custom --no-owner --no-acl \
  | age -r "$BACKUP_RECIPIENT" -o "$BACKUP_FILE"
# Verify decryption and restore only into a NEW authorized isolated database.
# Do not replay old owner/ACL grants; provision reviewed roles and grants explicitly.
age --decrypt -i "$BACKUP_IDENTITY" "$BACKUP_FILE" \
  | PGSSLMODE=verify-full pg_restore --dbname="$RESTORE_DATABASE" \
      --role=jetpack_migrator --no-owner --no-acl --exit-on-error --single-transaction
```

The operator must verify the restore connection targets the **new** database before
running this template. pg_dump covers one database, not role definitions, CA/secret
management, PostGIS compatibility, retention policy or every deployment artifact.
Snapshot role definitions separately without password hashes and recreate reviewed
grants. Do not assume PostgreSQL 16 rehearsal covers managed PostGIS (#51).

A database restore is a separate, explicitly approved recovery, **not** a normal
application rollback. It can discard post-backup writes and resurrect revoked
sessions, old temporary credentials or passkey counters. Preserve the failed state,
stop writes, reconcile all post-backup account/security and Mission changes, and
restore to a new target. Before reopening, revoke restored sessions and reconcile
credential/passkey revocations and counters under a reviewed recovery plan; require
fresh login and verified recovery. Never overwrite/delete original tracks or erase
newer recordings to make a rollback pass. Reopen only after approval and acceptance
on the recovery target and preserve an audit trail without sensitive payloads.

## 6. Executed disposable restore rehearsal

The original documentation-only rehearsal ran
on 2026-12-25 using two **job-owned** `postgres:16` containers: no deployed database,
no host ports, `--network none`, 0.5 CPU/256 MiB per container and tmpfs PGDATA.
No existing container/volume was stopped or deleted and no paid resource was used.

Reviewer-local repeat command (the harness is intentionally scratch-only, not a
production migration or backup utility):

```sh
python3 -B /home/bob/.hermes/profiles/jetpack/cache/scratch/release-audit/restore50/rehearse.py
```

Scratch evidence is `release-audit/restore50/evidence.json`; the harness and exact
migration snapshots remain alongside it for parent review. The harness is tied to
the read-only `35-api` source path, creates fresh randomized resource names/secrets,
never accepts a deployed target, and removes only containers with its exact owner
label. It deletes generated passwords, TLS keys/certificates and the transient dump
afterward. Use the reviewed migration snapshots to compare inputs before repeating.

The executed sequence was:

1. Snapshot and SHA-256 the four migration files; generate one-use credentials and
   independent self-signed localhost certificates in mode-0700/0600 scratch state.
2. Start empty source/restore containers; enable TLS using their own certificates.
   Connect via `psql -h localhost` with `PGSSLMODE=verify-full` and explicit CA;
   assert `pg_stat_ssl.ssl=true`. Create separate NOLOGIN migration/app test roles;
   `SET ROLE` exercises their actual non-superuser privileges without provisioning
   reusable runtime credentials. Service login authentication itself is not tested.
3. Apply each migration once as migration role, seed two synthetic users/devices,
   five sessions (user/device/expired/revoked), two email rows and two passkeys;
   apply the grant list above. Hash fields/passkey bytes are schema-only synthetic
   placeholders, not usable authentication fixtures.
4. Execute the following commands through `docker exec` over verified TLS (PG*
   parameters injected inside only the owned container), then reapply reviewed grants:

   ```sh
   pg_dump -h localhost -U postgres -d jetpack -Fc --no-owner --no-acl
   pg_restore -h localhost -U postgres -d jetpack --role=jetpack_migrator \
     --no-owner --no-acl --exit-on-error --single-transaction
   ```

5. Programmatically compare every table count and canonical complete-row JSON
   fingerprint before/after. Execute rejection/privilege/cascade tests below,
   rolling back allowed mutations, and compare the entire state again.
6. Confirm name-mismatch and wrong-CA TLS connections fail. Remove only the two
   labeled job-owned containers; verify zero matching containers remain. No host
   ports or persistent volumes were allocated.

### Verified results

PostgreSQL: `16.14 (Debian 16.14-1.pgdg13+1)`.
Image ID: `sha256:44cbf408c5417a24daf1b1ec94625f34251ee99af8c3a51e73900a8769457038`.
Successful runs: `jetpack-restore50-db645b343b`, 18:26:28–18:26:48 UTC, and
`jetpack-restore50-ea5d17c1f4`, 18:29:31–18:29:53 UTC; both exit 0. The repeat
also inspected Docker isolation metadata before proceeding: network mode `none`,
no published ports and no volume mounts. Its evidence records 22 named checks.

| Table | Before | Restored |
| --- | ---: | ---: |
| users | 2 | 2 |
| devices | 2 | 2 |
| sessions | 5 | 5 |
| email_credentials | 2 | 2 |
| passkeys | 2 | 2 |

Complete-row fingerprints matched:
`d9ce7895ae2763849af252d1dcaca3a64057cb3ae253fd18e828bb967660bd57`.
Transient custom dump: 9707 bytes. All post-test rows/counts also matched.

- Cross-account device session, orphan device owner and orphan passkey owner:
  rejected, SQLSTATE `23503`.
- Wrong digest length and inconsistent temporary-password expiry: rejected, `23514`.
- Duplicate email: rejected, `23505`.
- App-role schema CREATE, user/device provisioning, credential DELETE and session
  owner rewrite: rejected, `42501`.
- Required session INSERT/revoke, password UPDATE and passkey INSERT/counter UPDATE:
  permitted under the minimal role; all test mutations rolled back.
- Restored state retains two valid user sessions, one separately classified device
  session and the expired/revoked rows. Deleting a synthetic device cascades only its
  device session; mutation rolled back. This is SQL validation, not live API auth.
- Verified TLS succeeds; hostname mismatch and unrelated CA both fail.
- Two owned containers removed; zero owned containers remain. Generated runtime
  secrets and dump deleted; harness, SQL snapshots and sanitized evidence retained.

The first setup attempt failed because `docker cp` did not make certificate files
visible inside tmpfs PGDATA. It was cleaned up (one owned container, none remaining).
The successful harness streams certificates through `docker exec -i` instead;
`attempt-1.json` preserves the sanitized failed result. No production fix or shared
Docker change was made.

Migration SHA-256 values:

```text
001_identity.sql             d2ee6855109754761e97252574f704bb567249466f15d59590c3383d1b1a9186
002_email_credentials.sql    8a21c39f3a140da2b933e9265fb432ddec2f303b102da6a016dfd985b6b3b985
003_temporary_credentials.sql 00603ddee91d1d79bc8aa6608c7834d137fed67acfe16427131cf4b98105a858
004_passkeys.sql             89fbdb7473eeec4c6a23f67a912a1afa17bf956f55761518dd8cd80513b4023c
```

Reviewer-local validation also ran successfully:

```sh
python3 -B /home/bob/.hermes/profiles/jetpack/cache/scratch/release-audit/restore50/validate.py
```

It verified 22 named restore checks, all four snapshot/current-source migration
checksums against this document, equality of all table counts/full-row fingerprints,
cleanup of secrets/dump, and `bash -n` syntax for the deployment/restore shell
blocks. Shell syntax validation is not execution of deployment commands.

**Remaining acceptance:** real browser/API/gateway integration, actual staging TLS
and network policy, encrypted retained-backup recovery, persistence across host
restart, maintenance rollback, real application-role login,
owner-scoped private APIs and maintainer approval. Disposable tmpfs restore success
alone does not complete #50 and does not authorize staging or private-data exposure.

## 7. Hosted pairing increment (#28/#50) — proposed, not rehearsed

Keep pairing closed until one reviewed, merged candidate includes the P4 API
and migration (#28), matching same-origin gateway (#50) and hosted approval UI
(#42). Test and switch them together. Neither the simulated UI nor a passkey-only
gateway is a compatible substitute. Verify the device protocol separately with
matching firmware; enrollment grants no sync access.

### Upgrade an existing 004 database in place

Follow §2 with writers stopped and verified history through 004. Preserve users,
password hashes, passkeys, sessions and device references. Do not rebuild, reseed,
reset credentials or replay 001–004. Compare 005 against the approved release
checksum and confirm it is unapplied. Run once as the migration owner and record
the result before proceeding; stop on ambiguous completion.

```sh
PGSSLMODE=verify-full psql -X -v ON_ERROR_STOP=1 -f "$RELEASE/apps/api/infra/migrations/005_pairing.sql"
```

Keep the §2 application grants. As object owner add only these privileges for
the non-owner application role (example name); verify effective grants after
upgrade and restore. Keep `READ COMMITTED` isolation.

```sql
GRANT SELECT, INSERT, UPDATE (state, code, secret_digest, account, approval, nonce, comparison, accepted, failures)
    ON public.pairing TO jetpack_api;
GRANT SELECT, INSERT, DELETE ON public.pairing_attempts TO jetpack_api;
GRANT SELECT, INSERT (user_id, public_key, name, model), UPDATE (revoked_at) ON public.devices TO jetpack_api;
```

Rehearse on a populated synthetic 004 database and repeat §5 recovery with 005.
Verify existing password and passkey logins retain their UUIDs. Legacy devices
without verified keys must retain their foreign keys but not appear as P4
enrollments. Unlike §6, scoped device insertion is now required; verify owner/key
rewrites, device deletion, user provisioning and DDL still fail.

### Runtime and gateway acceptance

- Before startup verify the service environment loads `libargon2.so.1` and
  `libsodium.so.23` (`libsodium23`, version 1.0.18 or newer with that ABI).
  Retain the passkey bundle, verifier, trusted CA and exact auth origin from §§1–3.
- Use the reviewed `infra/staging/gateway.conf.in` with a loopback-only backend.
  Allow only the specified methods and callers under `/v1/pairings` and
  `/v1/devices`. Overwrite `X-Real-IP` with one trusted client address. Reject
  mixed credentials. Preserve browser session, `X-Jetpack-Account` from `/v1/me`,
  CSRF and mutation Origin checks. Creation is anonymous; allow `Authorization:
  Pairing …` only for device status, confirmation and cancellation. Never log
  request paths, queries, headers, bodies, client addresses or SQL parameters.
- Never expose `POST /internal/pairing/invalid`. For local 401 rejections with
  nonempty Authorization, send only the trusted client IP and an empty body to
  that internal endpoint. Do not count upstream 401s twice. Through actual TLS
  nginx, API and disposable PostgreSQL, mix gateway rejects and wrong device
  secrets; require one shared budget, `429` and `Retry-After`.
- Exercise explicit approval, device confirmation, enrollment receipt, inventory,
  cross-account denial and revocation including linked sessions. On failure keep
  traffic closed using §5. Do not drop pairing data or resurrect revoked devices.
