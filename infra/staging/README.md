# Jetpack staging gateway proposal — not deployed

Refs #50; integration context PR #57. Base: `0a3da443cece014dece0c506660d387b1870f8b2`.
This directory changes no application code. It is an independently reviewable
HTTP-context nginx include and a synthetic, actual-nginx routing/security harness.
No deployment, service restart, shared nginx validation, database access, secret
inspection, commit, push or external write is authorized by this proposal.
Independent coordinator review and explicit maintainer infrastructure approval
remain required.

## Proposed scope

Replace only the Jetpack staging site's two server blocks with the rendered
`gateway.conf.in`, including its three uniquely named Jetpack-only shared-memory
zones and status-only log format in the surrounding `http` context. Do not edit
another vhost, shared trust/real-IP policy, service, environment or database.
Do not add another active copy of the old server blocks or zone declarations.

The template deliberately supports only the present single-file web build:
`/`, `/index.html`, `/universe.json`, `/v1/me`, password login/logout/change-password,
and the four passkey registration/login options/verify routes. Unknown paths,
including public `/health`, remain 404. Passkey and password actions require POST;
identity and fixture reads permit GET/HEAD. There is no catch-all API proxy.

- Passkey **verify** requests: 32 KiB maximum; password and options: 4 KiB.
  These are transport byte limits, not JSON/schema validation; the API still
  validates content type, origin, ceremony, password and credentials.
- `/universe.json` aliases a **synthetic-only** file outside the public root.
  Each request uses internal `auth_request /_session` to `/v1/me`, forwards the
  browser cookie, removes bearer Authorization, and sends no request body.
  Every proxied browser route also removes Authorization. Bearer-only access is
  intentionally unsupported on this browser-only gateway. No JWT/local cookie
  parsing or authentication is implemented in nginx.
- Private reads fail closed on 401/403 or upstream failure. Auth-request upstream
  outage returns 500; direct API outage returns 502. No stale fixture fallback.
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
| `PRIVATE_FIXTURE` | `/var/lib/jetpack-staging/synthetic/universe.json` (new synthetic file only) |
| `BACKEND` | `127.0.0.1:18080` |
| `ACCESS_LOG` | `/var/log/nginx/jetpack-staging-safe.access.log` (new status-only file) |

Certificate *path strings* are preserved, not certificate/private-key contents.
HTTP ACME handling and the fixed-host HTTPS redirect are preserved. Deployment
must retain both IPv4 and IPv6 listeners; the isolated harness tests IPv4 only.
The fixture must be a regular, non-symlink synthetic file readable by the nginx
worker, in a directory not writable by that worker. The public directory must
contain no private fixture copy or symlink; do not copy private map data there.
No install/render script is included: prevent accidental privileged execution.

## Reproduce the isolated tests

Prerequisites: existing nginx with HTTP SSL/auth_request/limit_req/limit_conn,
OpenSSL CLI, Python standard library, and a user-writable stable scratch root.
No Python packages, Docker, copied toolchains, root or sudo are needed.

From the worktree root:

```sh
python3 -B infra/staging/test_gateway.py --mode baseline Gateway.test_01_passkey_routes
# Expected RED: four 404 != 200 failures, not an infrastructure setup error.
python3 -B infra/staging/test_gateway.py
# Expected GREEN: 11 tests.
git diff --check
```

The harness starts a threaded synthetic HTTP backend on a kernel-selected
loopback port, generates one-use localhost TLS material inside its own 0700
scratch directory, renders **the actual candidate template**, runs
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

Final recorded complete run: `python3 -B infra/staging/test_gateway.py`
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

1. Coordinator independently reviews the exact four files, content hashes and
   final test output. Reconcile against the eventual PR #57 release and rerun
   this suite after any edits. Publication/CI and security merge gates are
   separate from permission to change infrastructure.
2. Obtain explicit maintainer approval for the exact Jetpack site replacement,
   new synthetic fixture path, status-only log path/retention, filesystem
   ownership/modes, timeout/rate policy and reload window. Separately approve
   any API binary/service/env/database changes; none are included here.
3. Within approved scope only, retain the previous site configuration and public
   artifact reference privately for rollback. Render all slots into an inactive
   candidate; confirm no tokens remain, duplicate server/zone declarations or
   changes to other vhosts. Provision only the approved synthetic fixture outside
   public root. Do not inspect credentials to render these known path slots.
4. A separately authorized operator validates the combined live nginx config,
   installs only this site's reviewed replacement and reloads nginx. This task
   does **not** authorize shared `nginx -t/-T`, installation or reload.
5. Perform same-origin real browser/API/database acceptance with synthetic
   accounts: password fallback, enrollment, logout and old-cookie rejection,
   passkey login/reload, identity stability, cookie attributes, origin checks,
   unauthorized/device fixture denial, no-cache and actual gateway limits.
   Confirm TLS, IPv6, ACME and safe logging on the deployed host. The isolated
   self-signed harness does not establish trusted live TLS or full-chain auth.
6. On failed gateway acceptance, restore only the saved site config and reload
   after authorized validation; recheck fail-closed access. Keep the synthetic
   fixture outside the root. Do not restore an unsafe public fixture or roll
   back/restart the API/database implicitly. Database recovery and release
   binary rollback compatibility remain separate approved runbook work.

This proposal establishes no API/E2E/live-staging, private-account isolation,
backup/restore, physical-authenticator or hardware acceptance. No secrets,
private maps, service environment, database or live TLS material were read.
