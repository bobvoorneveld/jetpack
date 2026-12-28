# P4 — Hosted Jetpack pairing

Proposed contract for P2, P3, W5 and firmware. Not a deployed API. A lookup is not approval; approval is not ownership. Only a committed P2 enrollment creates an owner.

## Credentials and lifetime

- Enter pairing locally. Keep a unique Ed25519 signing key in protected device storage. Never export the private key. The server validates the raw 32-byte public key and computes the fingerprint as the **raw 32-byte SHA-256 digest of those bytes**, not of text or a container. Compare the full digest, not a display prefix.
- At issuance generate an independent 32-byte random **device secret** with the server OS CSPRNG. Deliver once over authenticated HTTPS to the initiating device. Store only its digest, bound to the invitation and fingerprint; compare using a library constant-time operation. Keep the secret in volatile device memory. It authorizes pairing-channel requests only, never enrollment by itself. Never transfer user cookies, passwords or tokens to hardware.
- Generate a unique random 16-byte invitation ID and a random eight-digit lookup string (leading zeros significant). Retry active code collisions. Display the code or temporary QR containing only version, code and fingerprint. An authenticated BLE client can obtain the same public fields. No secrets in URLs, QR, analytics, crash reports or logs. Redact codes, proofs and request bodies too.
- The authoritative server records `expiresAt = issuedAt + 300` UTC epoch seconds. Every live operation, including the final transaction, requires `now < expiresAt`. No grace, refresh or extension on progress. Cleanup is not an authorization check. On timeout, clear local state and start again with fresh values. Pairing never interrupts offline recording.

## JSON API

All paths below are POSTs under `/v1` on the single hosted origin. Use TLS with server identity verification, `Cache-Control: no-store`, strict JSON fields and canonical padded standard Base64 for binary data. Reject malformed lengths, duplicate fields and caller-supplied owner IDs. `U` requires a live user session on every call (same-origin and CSRF checks for cookies); device tokens cannot substitute. `D` requires `Authorization: Pairing <deviceSecret>` scoped to the body `id`. Do not mix principals. Creation has no account session.

For the hosted P4 integration, `U` also sends `X-Jetpack-Account` with the expected account UUID. This is a guard against a changed session, not a way to select an owner. Derive ownership from the authenticated session and reject a mismatch. Do not send this header on device requests.

| Path | Caller and body | Success and effect |
|---|---|---|
| `/pairings` | Device `{publicKey,name,model}` | 201 `{id,deviceSecret,code,fingerprint,expiresAt}`; create `pending`. Treat labels as untrusted display text. |
| `/pairings/lookup` | U `{code}` | 200 `{id,name,model,fingerprint,expiresAt}` only while pending. No reservation. |
| `/pairings/approve` | U `{id,fingerprint}` | After explicit user action matching the displayed device, atomically bind the session account and fingerprint; 200 `{state:"approved",comparison,expiresAt}`. Close lookup. |
| `/pairings/status` | D or approving U `{id}` | 200 `{state,expiresAt}`. While approved include `comparison`; only D also gets `{approvalId,nonce,audience}`. Poll no faster than once per five seconds. |
| `/pairings/confirm` | D `{id,signature}` | Only after a new local acceptance and valid proof. Atomically consume the challenge; 200 `{state:"confirmed"}`. Still no owner. |
| `/devices/pair` | Approving U `{id}` | Only from confirmed; 201 `{deviceId,fingerprint}` after commit. State becomes `enrolled`. |
| `/pairings/cancel` | D or approving U `{id}` | 204; invalidate any live invitation, including confirmed. Before approval only D may cancel; closing a lookup just dismisses it. |

## What the button authorizes

Only the winning approval creates a fresh random 16-byte `approvalId` mapped immutably to the account, 32-byte random `nonce` and independent six-digit `comparison` string. Both screens show that comparison, **not** the lookup code. On mismatch or an unsolicited prompt, reject locally and cancel. Clear buffered presses. Firmware must wait for a deliberate new physical button action on the displayed approval before signing; no remote button endpoint or client-provided `physical` flag. A signature proves key possession, not the integrity of compromised firmware.

Use a maintained library such as libsodium's single-part Ed25519 detached signing and verification APIs. No custom cryptography. Sign the exact concatenation of ASCII `jetpack:p4:physical-accept:v1`, a zero byte, the configured HTTPS origin (`audience`, ASCII without trailing slash), a zero byte, then raw `id`, `approvalId`, fingerprint, nonce, six ASCII comparison digits and `expiresAt` as unsigned 64-bit big-endian seconds. Firmware checks origin, invitation and local fingerprint first. Server reconstructs from stored fields only, verifies the 64-byte signature with the pinned public key and rechecks the live approval under lock. Reject a changed context, key, account binding, nonce or deadline. Never accept a P3 signature for pairing or vice versa.

## Failure and concurrency rules

- Return `{error:"invalid_request"}` (400) for syntax, `unauthorized` (401) for invalid credentials, `unavailable` (404) for unknown codes, foreign invitations or inaccessible records, and `invalid_transition` (409) for authorized out-of-order, mismatched, replayed or conflicting requests. Never disclose another owner. An authenticated bound user may read terminal status, including `expired` or `cancelled`; live operations on these return 410 `closed`. Other callers get no terminal details. Discard device secrets and outstanding proofs on closure. After a lost final response check the owner's `GET /v1/devices`, not another enrollment.
- Enforce shared atomic rolling limits before lookup: five per account and 20 per source IP in 60 seconds, hits and misses alike. Limit creation to five per IP and fingerprint per 60 seconds; limit approval attempts to five per account per 60 seconds. Limit invalid device credentials to five per IP per 60 seconds. After five failed confirmation attempts for one approved invitation, block further confirmations until expiry; cancellation remains possible. Use 429 `throttled` with `Retry-After` seconds until the limit clears. Never reset on reconnect.
- Serialize approval, confirmation, cancellation and enrollment against the same invitation. A conditional transition must affect exactly one row. At enrollment recheck account, deadline, accepted proof binding and revocation policy; insert the device with a unique fingerprint and consume the invitation in **one transaction**. Never upsert ownership. An existing binding (even to the same user) denies enrollment and closes competing invitations as `conflict`. Invalidate all outstanding invitations for the key on enrollment or revocation; unlink cannot revive them. If cancel wins, enrollment fails; if enrollment wins, cancellation cannot unlink. Use P2 owner-authorized revocation instead.
- On a known storage failure before commit, roll back both writes, return 503 `unavailable` and grant nothing. If the hosted API cannot determine whether COMMIT succeeded, return 504 `outcome_unknown`. Do not assume rollback or retry enrollment blindly. Check the authenticated owner's device list as for a lost final response.
- No pairing response grants sync access. P3 requires its own fresh single-use expiring challenge, device and audience binding, library proof verification and current non-revoked enrollment before issuing a scoped 15-minute device token.

## Reference model

From the repository root run `python3 -B -m unittest discover -s docs/pairing -v`. See [TDD evidence](TDD.md). Python standard library only.

`pairing.py` starts after issuance at second zero. One instance represents one resolved code and fixed synthetic fingerprint `key`. `user` is a validated session principal, `device` denotes a matching secret, and the challenge object plus account represent a verifier's accepted context, **not** a wire proof. `physical` is a firmware event. Events run serially; the shared owner map represents committed bindings. `denied` collapses transport errors. The model covers the per-user lookup window for one invitation and its confirmation budget, not distributed IP limits, wire parsing, clocks, cryptography, actual hardware or database races.

The existing Swift `PairingStore` supplies P1's fingerprint length, five-minute lifetime and single-use redemption precedent. Its in-memory `redeem` alone does not implement these gates or durable atomic ownership. P2/A4 still need integration tests for concurrent transactions, rollback, restart and revocation; firmware needs physical verification.
