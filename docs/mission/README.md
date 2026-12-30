# JPMF 1.0 — original Mission file (`.jpm`)

This is the original file contract for [#20](https://github.com/bobvoorneveld/jetpack/issues/20). The [upload protocol](#incremental-upload-21) transports the file unchanged. Generate one nonzero UUID on the device at manual Start. Keep it through retries. Keep the original until final acknowledgement, including after a timeout. No owner, enrollment ID or derived discoveries come from the file.

## Byte layout

Concatenate the header and frames without padding. Integers are little-endian; `i` means two's complement, `u` unsigned, suffixes give widths in bits. Each unit ends in its own little-endian u32 CRC-32/ISO-HDLC over all its preceding bytes including the length (reflected polynomial `0xedb88320`, initial and final XOR `0xffffffff`, check `123456789` → `0xcbf43926`). This detects damage, not forgery.

| Header offset | Field |
| --- | --- |
| 0 | Four ASCII bytes `JPMF` |
| 4 | u8 major 1, u8 minor 0 |
| 6 | u16 header length including CRC: 48 |
| 8 | UUID, 16 bytes in canonical string order, without separators |
| 24 | i64 UTC start, Unix milliseconds, 0 through `Int64.max - UInt32.max` |
| 32 | u32 nominal interval in ms, positive; normally 1000 (1 Hz) |
| 36 | u32 target block duration in ms, positive; normally 60000 |
| 40 | u8 compression 1 (delta below), u8 integrity 1 (CRC above), u16 reserved zero |
| 44 | CRC |

Every frame is `type:u8, totalBytes:u32, sequence:u32, payload, CRC`. Length includes the entire frame (13–65536 bytes). Sequence starts at zero and increases by exactly one per frame, including optional frames. Types 128–255 are optional extensions: validate framing, sequence and CRC, then skip the opaque payload. They cannot change the interpretation of required frames. Reject other unknown types, unsupported versions, algorithms or header lengths. No trailing bytes in known payloads or after Stop.

## Timeline

Event types 1 Start, 2 Pause, 3 Resume and 4 Stop each carry only `elapsed:u32` in milliseconds since Start, **including pauses**. UTC is start plus elapsed. The first frame must be Start at zero, making segment zero active. Only Pause can suspend an active segment; only Resume can reactivate recording, incrementing the segment number even if the previous segment had no valid fixes. Stop is mandatory, last and allowed while active or paused. A completed recording can contain no fixes.

Times across all events and fixes must never decrease. Keep tied timestamps in `(sequence, zero-based fix index within block)` order. Never sort by time alone. Connect fixes only within the same Mission and segment; never bridge pauses. Later discovery processing is separate (#22).

## Fix blocks (type 5)

Only while active: `segment:u32, count:u16` then exactly `count` fixes, at least one. Segment must match the timeline. Aim for 60 **seconds**, not 60 samples. Flush on pause or stop; shorter and variable blocks are valid. The target is a writer hint, not a check on duration. Start each block independently with one absolute fix:

| Mask bit | Absolute field | Valid values |
| --- | --- | --- |
| 0 | u32 elapsed ms | nondecreasing |
| 1 | i32 WGS84 latitude × 10⁷ | −900000000…900000000 |
| 2 | i32 WGS84 longitude × 10⁷ | −1800000000…1800000000 |
| 3 | i32 horizontal uncertainty in mm | −1 or nonnegative |
| 4 | i16 HDOP in hundredths | −1 or nonnegative |
| 5 | i16 satellites used | −1 or 0…255 |
| 6 | u16 status flags | bit 0 must be set (valid fix); retain other bits verbatim |

For bits 3–5 only, −1 means unknown, distinct from zero. Never emit invalid fixes. Each subsequent fix begins with a u8 mask (bit 7 clear). Predict elapsed as previous elapsed plus nominal interval. Predict every other field as its previous **numeric** value, including −1. Set bits only for nonzero differences `actual − predicted`. Emit those signed differences in increasing bit order, ZigZag mapped (`2d` for nonnegative, `−2d−1` otherwise) then shortest unsigned LEB128, at most five bytes (low seven bits first, high bit indicates continuation). Use wide arithmetic before range checks, including longitude changes across the date line. A zero mask advances just the nominal time. Do not infer time from block size.

## Storage and failure behavior

Reject more than 8 MiB, 100000 frames or 250000 fixes. Check lengths before slicing and validate reconstructed values at every fix. Reject malformed, truncated or unfinished recordings as a whole; never replace an existing original with a partial decode. These are service limits, not measurements of hardware capacity. Abrupt power loss and flash durability still need device tests.

[Migration 007](../../apps/api/infra/migrations/007_missions.sql) stores the exact bytes, including skipped extensions, with version, UTC start, elapsed duration through Stop, fix count and the authenticated owner/device in one row. Only complete files exist here. An owner-scoped UUID collision inserts nothing. Receipt checks constrain both owner and recording device. Unlink revokes access, not user history. Never log bytes, coordinates, parameters or private query results.

The [frozen synthetic fixture](../../apps/api/Tests/JetpackAPITests/MissionTests.swift) is the concatenation of the individually Base64-decoded `missionFrames` entries. It includes a nearly 60-second block, tied times, an optional extension, a pause and a short resumed block. See [API verification](../../apps/api/README.md#original-missions-20) for disposable PostgreSQL checks.

## Incremental upload (#21)

These are API routes, not a deployed gateway or a device implementation. Use a P3 device bearer over HTTPS. Both POSTs require `Authorization: Bearer <token>`, `Content-Type: application/octet-stream` and `X-Jetpack-Mission: <nonzero hyphenated UUID>`. No cookies or content encoding. Send each header once. The server derives owner and enrollment from the active session, never from the file or a caller-supplied identity. All integers below are unsigned decimal with no leading zeros except `0`.

1. **While recording or catching up:** `POST /v1/missions/append` with `X-Jetpack-Offset` (initially `0`) and 1–65536 raw bytes. Only send immutable bytes, starting with the header. Frame boundaries need not match requests. Keep the exact pending request across offline periods and restarts. Wait for HTTP 200 `{"nextOffset":73}` (example) before advancing. An exact replay at the same offset, length and contents returns the current durable end, not necessarily the end of that batch. Gaps, changed bytes and different chunk boundaries over previously accepted bytes conflict. No prefix is a complete Mission, even if it includes Stop.
2. **After Stop and all appends:** persist the finalization request locally. `POST /v1/missions/finalize` with empty body, `X-Jetpack-Size` (82–8388608) and `X-Jetpack-SHA256` (64 lowercase hexadecimal digits over the entire exact file, including CRCs and optional frames). The server checks contiguous bytes, length, digest, complete JPMF decoding and matching UUID. It inserts the original and metadata and deletes only its staged chunks in one transaction.
3. **Receipt:** only HTTP 200 JSON with matching `mission` (lowercase UUID), `size` (number) and `sha256` (lowercase hex) confirms durable completion. Keep the original until then. Repeat the same finalize after a timeout, lost response or restart. The immutable original supplies the same receipt for the same recording enrollment; another device cannot retrieve it. Further appends conflict. A sibling may stage its own data but cannot replace the owner's original. Different owners can independently use the same UUID.

Responses use `Cache-Control: no-store`. Errors have empty bodies. `400` means malformed fields or wrong body shape; `401` means denied (renew an expired session for the same enrollment); `415` means unsupported representation. `413` covers body/append limits, including 8 MiB total and 8192 chunks per file. Batch enough bytes together to stay within both limits. `409` means conflict, including a missing prefix, mismatched size/digest, UUID collision or 16 unfinished files already open on this enrollment. `422` means the matching bytes are not a complete valid Mission for this UUID. Do not overwrite or discard the local file on rejection. Treat `503`, other transport failures and uncertain commit outcomes as unconfirmed; back off and repeat the exact request, not a new UUID. No reset, automatic expiry or partial-download endpoint exists.
