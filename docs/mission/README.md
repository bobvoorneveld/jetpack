# JPMF 1.0 — original Mission file (`.jpm`)

This is the internal API storage contract for [#20](https://github.com/bobvoorneveld/jetpack/issues/20), not a recorder, FIT import, network endpoint or acknowledgement protocol. Generate one nonzero UUID on the device at manual Start. Keep it through retries. Keep the original until final acknowledgement, including after a timeout. No owner, enrollment ID or derived discoveries come from the file.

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

[Migration 007](../../apps/api/infra/migrations/007_missions.sql) stores the exact bytes, including skipped extensions, with version, UTC start, elapsed duration through Stop, fix count and the authenticated owner/device in one row. Only complete files exist here; #21 must define partial batches, retries, conflicts and final acknowledgement. An owner-scoped UUID collision inserts nothing, without retrieving, comparing or changing the existing row. Any future comparison must constrain both owner and recording device. Unlink revokes access, not user history. Never log bytes, coordinates, parameters or private query results.

The [frozen synthetic fixture](../../apps/api/Tests/JetpackAPITests/MissionTests.swift) is the concatenation of the individually Base64-decoded `missionFrames` entries. It includes a nearly 60-second block, tied times, an optional extension, a pause and a short resumed block. See [API verification](../../apps/api/README.md#original-missions-20) for disposable PostgreSQL checks.
