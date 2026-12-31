# Jetpack staging gateway proposal — not deployed

Refs #36, #50, #28 and #29. Pairing proposal base: `97d0998`. Original PR #57 context base: `0a3da443cece014dece0c506660d387b1870f8b2`.
This directory changes no application code. It is an independently reviewable
HTTP-context nginx include and a synthetic, actual-nginx routing/security harness.
No deployment, service restart, shared nginx validation, database access, secret
inspection, commit, push or external write is authorized by this proposal.
Independent coordinator review and explicit maintainer infrastructure approval
remain required.

## Proposed scope

Replace only the Jetpack staging site's two server blocks with the rendered
`gateway.conf.in`, including its five uniquely named Jetpack-only shared-memory
zones and status-only log format in the surrounding `http` context. Do not edit
another vhost, shared trust/real-IP policy, service, environment or database.
Do not add another active copy of the old server blocks or zone declarations.

The template deliberately supports only the present single-file web build:
`/`, `/index.html`, `/v1/me`, password login/logout/change-password,
the four passkey registration/login options/verify routes, and the explicit
pairing, device authentication, inventory, discovery, Mission read and upload routes below. Unknown paths,
including public `/health`, remain 404. Passkey and password actions require POST;
identity reads permit GET/HEAD. Mission reads require GET. There is no catch-all API proxy.

- Passkey **verify** requests: 32 KiB maximum; password and options: 4 KiB.
  These are transport byte limits, not JSON/schema validation; the API still
  validates content type, origin, ceremony, password and credentials.
- `/universe.json` and its former `/_session` helper are not routed. Even authenticated
  clients get 404. There is no fixture fallback on API failure. Existing identity
  and password routes still strip Authorization. No cookie validation in nginx.
- HTTPS responses, including errors, get `Cache-Control: no-store`; proxy caching
  and store are off, upstream cache/validator headers are hidden, static ETag,
  Last-Modified and conditional validation are disabled. The pre-existing CSP,
  nosniff and noindex policy are retained. Cookies pass through unchanged; this
  proposal does not invent API session attributes.
- Auth traffic: 5 requests/second per source IP, burst 10, immediate 429 above
  budget. All HTTPS content: 20/second per IP, burst 40. Active HTTPS requests:
  maximum 8 per IP, excess 429. Auth locations explicitly retain the general
  rate limit because nginx does not inherit it after a local limit_req.
- Header/body inactivity: 3 seconds; upstream connect: 1 second; upstream send:
  3 seconds; upstream read: 10 seconds (above the API verifier's five-second
  process deadline); downstream send: 10 seconds; idle keepalive: 15 seconds.
  HTTP redirect/ACME also has 3-second header/body and 10-second send timeouts.
  There are no proxy retries. TLS 1.2/1.3 only.
- Access logging contains **only numeric status, sent bytes and request duration**;
  never IP, method, URI, query, cookie, body, Authorization or request headers.
  Site error logging is disabled because nginx errors can contain raw request
  lines. This trades detail for credential privacy; use safe status metrics.
  Pre-vhost/global logs and backend logs are outside this isolated proposal and
  must be separately reviewed before claiming end-to-end log privacy.

These rates are per IP, not a distributed/aggregate DoS budget. NAT users share
limits. Connection limiting counts requests only after headers are read, not all
TCP/TLS sockets. Inactivity timeouts are not absolute wall-clock deadlines;
slow trickle traffic and shared-host capacity still require operational review.
No real-IP trust changes or public firewall changes are proposed.

## Pairing, device authentication and inventory proposal

Follow [P4](../../docs/pairing/README.md) with a 4 KiB body limit and the
existing general HTTPS limits. Only literal paths without query strings are
allowed here. Unknown targets return 404, wrong methods 405 (including HEAD),
and missing, conflicting or unsupported credential combinations 401 unless
the shared invalid-device budget returns 429 with `Retry-After`.

| Method and path under `/v1` | Caller |
| --- | --- |
| POST `/pairings` | Anonymous device creation |
| POST `/pairings/lookup`, `/pairings/approve`, `/devices/pair` | User |
| POST `/pairings/status`, `/pairings/cancel` | User or device, never both |
| POST `/pairings/confirm` | Device |
| POST `/devices/challenge`, `/devices/token` | Anonymous at the gateway; no Origin |
| GET `/devices`, DELETE `/devices/{uuid}` | User |

- User: require Cookie, `X-Jetpack-CSRF: 1` and `X-Jetpack-Account`, including
  on GET; forward Origin as supplied. No Authorization. Confirm this GET policy
  and account header with browser/API owners before integration.
- Device: forward only `Authorization: Pairing <secret>` on device-capable
  routes. No cookies, CSRF or account header there for device requests; anonymous
  creation takes none of these headers or Authorization.
- Device authentication (#29): reject nonempty Origin, Cookie, Authorization,
  `X-Jetpack-CSRF` or `X-Jetpack-Account`. Forward the JSON body unchanged;
  the separate API must validate the challenge and proof before issuing a token.
  As with P4, nginx header variables cannot reliably distinguish absent from
  empty fields or detect all duplicates. These two routes preserve empty
  Authorization fields for rejection by the API instead of using the P4 map.
  After building the API and web app (see Saved Missions below), use the API smoke virtual environment with nginx and
  Docker (cached postgres:16) on Linux. Run `python3 -B infra/staging/device_chain.py`
  from the repository root to verify both empty-header denials, a valid
  exchange and a rejected replay through local HTTPS after synthetic P4 enrollment.
- Overwrite both X-Real-IP and X-Forwarded-For with `$remote_addr`. This assumes
  a direct peer or separately verified real-IP trust policy. Do not trust other
  forwarding headers for throttling. No shared real-IP settings changed.
- On these exact methods and paths only, local credential rejections with
  nonempty Authorization trigger an internal POST to `/internal/pairing/invalid`
  on the same backend. Send only the proxy's Host and Connection headers and
  X-Real-IP from `$remote_addr`, never client headers, query or body. The API
  must atomically debit the same budget as invalid device secrets and return
  401 or 429. Do not retry the original operation, fall back to cookies, or
  debit an API-generated 401 twice. Direct public access returns 404. Keep
  the backend private; the synthetic tests do not establish atomic accounting.
- These are routing guards, not authentication. The API must still check exact
  Origin as applicable, duplicate and malformed inputs, live session and account
  binding, canonical device secret and proof, ownership and P4 rolling budgets.
  The synthetic backend only echoes requests; it proves none of these checks.

## Saved Missions (#36, #7)

Proxy only literal `GET /v1/missions` and `GET /v1/missions/<UUID>` to the
[owner API](../../apps/api/README.md#saved-missions-36-7). No query strings,
encoded aliases or trailing slashes. Require the inventory cookie/account/CSRF
combination. Preserve headers for the API to reject mixed or stale credentials;
these are not pairing attempts. Disable access logs for these locations, including
errors. Do not enable proxy caching or private response spooling to disk.

Run from the repository root on Linux with the [API smoke environment](../../apps/api/README.md),
the [web toolchain](../../apps/web/README.md), OpenSSL, nginx, Docker with cached
`postgres:16` and a private writable `TMPDIR`. Build both components from the same
revision before testing; the chain reuses the debug executable and single-file web build.

```sh
(cd apps/api && swift build -j 2)
(cd apps/web && npm ci && npm run build)
python3 -B infra/staging/device_chain.py
```

This disposable loopback test enrolls a synthetic key through the P4 routes:
create, owner lookup and approval, device status and signed confirmation, then
owner pairing. It gives the paused JPMF fixture a fresh UUID and header CRC.
After uploading 73 bytes, the simulated device drops its P3 session and keeps
only its signing identity and original file. A fresh challenge and token under
the same enrollment let it repeat the exact first chunk and resume at the
returned offset. The test compares both successful token responses' `deviceId`
with the P4 enrollment UUID. Upload and discovery calls share the five-request/second limit.

An incorrect digest must leave the index empty. The client discards the first
valid finalize reply; an independent owner read must see the Mission before
the identical retry. The retry must return the original UUID, size and SHA-256,
with one stored Mission and no remaining chunks for that upload. The test also
checks owner-only reads, stale account and device denial, and the blocked legacy route.

Isolated Chromium signs in through the built dashboard over certificate-pinned
HTTPS to nginx, Swift and TLS PostgreSQL. No routes are mocked. On login and reload,
the browser's index and detail must match independent owner reads. The test selects
the dated Mission, checks both layers and two separate polylines (five and two fixes),
then logs out and verifies an empty second account in the same browser. It rejects
fixture requests and checks the owner's stored bytes against the finalize digest.
This does not test a deployed service, public certificate or physical device.

## Device discoveries (#66, #22)

Only literal `GET /v1/device/discoveries` with a P3 bearer. Reject aliases, queries,
other methods and mixed browser headers. Pass the original bearer to the
[API](../../apps/api/README.md#device-discoveries-66-22) for device authorization.
Share upload admission limits, disable access logging and disk buffering of the
private response, and never cache it. The device chain above checks exact empty
and finalized JPD1 bytes, unchanged retries and denial after device revocation.

## Mission upload proposal (#21)

Only literal HTTPS `POST /v1/missions/append` and `POST /v1/missions/finalize`
are proxied. Queries (even `?`) and normalized aliases return 404, wrong methods
405. Follow the [upload contract](../../docs/mission/README.md#incremental-upload-21).
This gateway requires fixed-length batches: append sends `Content-Length` of
1–65536 bytes, finalize sends zero or omits the length with no body. No chunked
transfer (400). Both require `application/octet-stream` without content encoding
(415). The 64 KiB cap (413) and matching body buffer are local to these routes.

The gateway passes the original P3 bearer (43 unpadded standard Base64 characters)
and Mission headers unchanged, replacing source IP headers and forwarded scheme.
Missing or malformed bearer and nonempty Cookie, Origin, Sec-Fetch-Site,
X-Jetpack-Account or X-Jetpack-CSRF return 401. nginx variables cannot distinguish
empty fields from absent ones; an empty Cookie still reaches the API for rejection.
Only the API checks token validity, enrollment, scope, Mission fields and receipt.
Do not treat gateway admission as authorization or a timeout as a failed commit.

Both endpoints share **two active uploads and 5 requests/second per IP, burst 10**
(429 on excess), in addition to the general HTTPS budgets. These limits apply
after local header checks. The existing inactivity and upstream timeouts apply,
with no proxy retry. Upload location access logging is off, including local
rejections; site error logging stays disabled. Other locations retain numeric
logs. Run the full isolated suite below for synthetic TLS forwarding, rejection,
incomplete-body timeout, admission, burst recovery and log checks. Its backend
is a test double, not the Swift service or evidence of durable storage.

## Exact deployment slots (for review only)

| Token | Proposed staging value |
| --- | --- |
| `HTTP_LISTEN` | `80` |
| `HTTP_IPV6_LISTEN` | `listen [::]:80;` |
| `HTTPS_LISTEN` | `443` |
| `HTTPS_IPV6_LISTEN` | `listen [::]:443 ssl;` |
| `SERVER_NAME` | `staging.jetpack.bobvoorneveld.nl` |
| `CERTIFICATE` | `/etc/letsencrypt/live/staging.jetpack.bobvoorneveld.nl/fullchain.pem` |
| `CERTIFICATE_KEY` | `/etc/letsencrypt/live/staging.jetpack.bobvoorneveld.nl/privkey.pem` |
| `PUBLIC_ROOT` | `/var/www/jetpack-staging/site` |
| `ACME_ROOT` | `/var/www/jetpack-staging/acme` |
| `BACKEND` | `127.0.0.1:18080` |
| `ACCESS_LOG` | `/var/log/nginx/jetpack-staging-safe.access.log` (new status-only file) |

Certificate *path strings* are preserved, not certificate/private-key contents.
HTTP ACME handling and the fixed-host HTTPS redirect are preserved. Deployment
must retain both IPv4 and IPv6 listeners; the isolated harness tests IPv4 only.
Do not copy private map data or fixture files into the public directory.
No install/render script is included: prevent accidental privileged execution.

## Reproduce the isolated tests

Prerequisites: existing nginx with HTTP SSL/limit_req/limit_conn,
OpenSSL CLI, Python standard library, and a user-writable stable scratch root.
No Python packages, Docker, copied toolchains, root or sudo are needed.

From the worktree root:

```sh
python3 -B infra/staging/test_gateway.py --mode baseline Gateway.test_01_passkey_routes
# Expected RED: four 404 != 200 failures, not an infrastructure setup error.
python3 -B infra/staging/test_gateway.py Rollback.test_retired_fixture_stays_blocked
python3 -B infra/staging/test_gateway.py
# Expected GREEN: 26 tests including pairing, inventory, discoveries, Mission reads, uploads and rollback.
git diff --check
```

The harness starts a threaded synthetic HTTP backend on a kernel-selected
loopback port, generates one-use localhost TLS material inside its own 0700
scratch directory and renders each template separately. For each one it runs
`nginx -p <owned-directory>/ -c <owned-directory>/nginx.conf -t`, then starts
that exact config with `daemon off; master_process off` on two high loopback
ports. It never signals or reloads the system nginx master. Cleanup terminates
only its Popen child and removes only its own scratch directory, TLS files and
synthetic logs. Setup failures also register cleanup. Test cookies, password
bodies and credential markers are fixed synthetic strings, not real secrets.

Ubuntu nginx 1.18.0 emits a startup warning trying its compiled-in default
`/var/log/nginx/error.log` before parsing the private config; access is denied,
so nothing is written there. It does not support `-e`; the parsed private config
uses `/dev/null` for error logging and an owned access-log path. No privilege
escalation was used. Port allocation has the usual bind-close/start race;
startup failure is reported rather than silently falling back to a live port.

For a separate pairing preflight check, run `python3 -B infra/staging/test_pairing_chain.py`
with Python 3.11 or newer. It hashes synthetic inputs without Git history or a
private map fixture and stops before Docker. It does not run the browser chain.
The full pairing harness supports `--negative` with `poll`, `fingerprint`,
`invitation`, `owner` or `timeout`.

## Execution evidence and provenance

Executed locally with nginx 1.18.0 and Python 3.14; no prior staging gateway
suite existed on the base commit.

Actual vertical slices, tests executed before each corresponding addition:

1. Observed-route synthetic baseline: all four passkey routes returned 404.
   Added only routing; focused test passed.
2. Verify-body boundary test: 32 KiB returned 413. Split verify routes from
   4 KiB routes; complete two-test suite passed.
3. Protected-fixture test: valid cookie returned 404. Added external alias and
   internal cookie-auth subrequest; complete three-test suite passed, including
   anonymous/revoked/expired/device-cookie fixture denial and cleared bearer.
4. Cache/logging/header test: root lacked no-store. Added headers, cache/validator
   suppression and safe logging; complete four-test suite passed.
5. Exact-route/method/ACME test: `/index.html` returned 404. Added index route,
   method restrictions and separate ACME/redirect server; five tests passed.
6. Timeout tests: delayed backend returned 401 instead of timeout; incomplete
   headers/body remained open beyond the client bound. Added explicit timeouts;
   seven tests passed. Read timeout was then raised from 3 to 10 seconds to
   exceed the actual verifier's five-second deadline, with a matching 12-second
   synthetic upstream delay; final full-suite execution tests the real 10 seconds.
7. Auth-rate and connection tests: all 24 auth requests returned 200; ninth
   overlapping request returned 200. Added scoped limits; nine tests passed.

Outage fail-closed, general-rate coverage and extra credential-marker checks are
subsequent regression coverage, **not additional test-first implementation claims**.
The cookie fixture intentionally models API decisions; it does not prove that
real API revoked/device/account sessions behave correctly.

Original pre-pairing complete run: `python3 -B infra/staging/test_gateway.py`
reported **11 passed in 33.964 seconds**, including successful owned-config `nginx -t`,
all four routes, exact 4096/4097 and 32768/32769 boundaries, cookie-gated fixture,
cache/log privacy, exact allowlist/ACME/redirect, actual read/header/body timeout,
auth/general-rate rejection and recovery, active-connection rejection/recovery,
and backend-outage denial after a successful warm fixture read.
Python AST parsing passed. `git diff --check` passed (the new files are untracked;
coordinator must include them explicitly in review).

Early harness setup attempts hit the default access-log permission and unsupported
nginx `-e`/HTTP `ssl_handshake_timeout` directives. Those were harness/config setup
errors, not behavioral RED evidence; the final configuration uses none of those
unsupported directives. No live configuration was changed to accommodate tests.

## Approval-gated change and rollback plan — not executed

1. Coordinator independently reviews both templates, harness, content hashes and
   final test output. Reconcile against the eventual PR #57 release and rerun
   this suite after any edits. Publication/CI and security merge gates are
   separate from permission to change infrastructure.
2. Obtain explicit maintainer approval for the exact Jetpack site replacement,
   status-only log path/retention, filesystem
   ownership/modes, timeout/rate policy and reload window. Separately approve
   any API binary/service/env/database changes; none are included here.
3. Keep the previous site and artifact reference privately for comparison only.
   **Never restore them verbatim:** an older site can serve the retired fixture
   to a signed-in user. Before cutover, render and validate `gateway.conf.in`
   and `rollback.conf.in` separately as mutually exclusive Jetpack includes.
   The maintenance rollback uses only the listener, server name, certificate
   path and ACME slots above. It disables site logging and takes the app and API
   offline at the gateway. Obtain approval for this downtime and rollback reload
   too. Stop if either configuration is unvalidated, has unresolved tokens,
   duplicates declarations or changes other vhosts. Do not inspect credentials.
4. A separately authorized operator validates the combined live nginx config,
   installs only this site's reviewed replacement and reloads nginx. This task
   does **not** authorize shared `nginx -t/-T`, installation or reload.
5. Perform same-origin real browser/API/database acceptance with synthetic
   accounts: password fallback, enrollment, logout and old-cookie rejection,
   passkey login/reload, identity stability, cookie attributes, origin checks,
   unauthorized/device track denial, no-cache and actual gateway limits.
   Confirm TLS, IPv6, ACME and safe logging on the deployed host. The isolated
   self-signed harness does not establish trusted live TLS or full-chain auth.
6. On failed gateway acceptance, replace only the Jetpack include with the
   reviewed maintenance rollback, validate the combined configuration and
   reload only as authorized. Verify HTTP ACME and redirect; over HTTPS expect
   404 with `no-store` for `/universe.json`, `/private/universe.json` and
   `/_session` with and without a synthetic session, and 503 for `/` and
   `/v1/me`. Stay in maintenance until a corrected release is approved.
   Do not restore a fixture or restart or revert the API/database. Recovery and release
   binary rollback compatibility remain separate approved runbook work.

This proposal establishes no API/E2E/live-staging, private-account isolation,
backup/restore, physical-authenticator or hardware acceptance. No secrets,
private maps, service environment, database or live TLS material were read.
