# First Mission bench firmware

Refs #13, #33, #43, #44, #46, #65 and #79. **v0.5.17 First Mission diagnostics** starts in live GPS mode. An unpaired device starts its bounded Security2 BLE session and shows its QR automatically, without a BOOT press. When started with saved credentials, the secure BLE bench advertises `wc:1` in its status and accepts `woff` (disconnect without forgetting) and `won` (reconnect). Check `WiFi:on` for an assigned IP, not just command acceptance. Disconnect does not power down the radio.

## Server identity boundary (#33)

The running bench still uses a RAM-only signing key. A restart loses that identity even if local Bluetooth trust survives. No flash writes, eFuse provisioning or new server permissions are introduced by this interface.

`benchPair::Client` can instead borrow a `Signer` for its entire lifetime. The provider must load the enrolled public key, reject a missing or changed signing key and never silently provision a replacement. A provider failure stops enrollment without falling back to RAM. `tests/pair_client.cpp` simulates client recreation and provider failures; it does not exercise protected storage, physical restarts or sync.

Only for disposable staging hardware, add `--build-property 'compiler.cpp.extra_flags=-DJETPACK_NVS_SIGNER -DJETPACK_DISPOSABLE_STAGING'` to the BLE debug compile. The signer rejects `JETPACK_PRODUCTION`. The default remains RAM-only. The explicit pairing worker reuses a valid identity or provisions one on NVS not-found, commits and verifies readback before contacting the fixed staging host. Storage is one 97-byte version-1 Ed25519 blob at `jp_signer/ed25519_v1`. Reads validate the keypair from its seed; signing checks the expected public key and never provisions. Errors stop the request without RAM fallback. `tests/device_signer.cpp` simulates NVS and crypto; `tests/pair_runtime.cpp` checks the worker gate.

Ordinary NVS is **not protected against physical extraction or replacement**. Never reuse this key in production. Loss of the entry cannot be distinguished from first use; revoke the old staging registration before deliberate replacement. A reboot alone does not enroll or sync. Verify continuity with a fresh device challenge, not a second pairing request or BLE reconnection. No physical persistence claim yet.

## Local BLE trust

The temporary Security2 QR remains the only bootstrap. An unpaired device starts it automatically on the first live loop and keeps it bounded to 15 minutes. Once the authenticated `jp-debug` service is available, status reports `lt:open`, including before Wi-Fi provisioning with `setup:1 wc:0`. The phone may then queue `trust:<8 uppercase hex ID>:<64 uppercase hex secret>`. The device displays the same six digits returned as `lt:wait:NNNNNN`. Compare both screens and press BOOT again within 45 seconds only when they match. `tstop`, disconnect, timeout, a concurrent control, or a stale command cancels the attempt.

The device stores only the ID and the Security2 SRP salt and verifier in the separate `jp_trust` NVS namespace. It never stores or logs the 64-character password. The record is write-once until physical revocation. A second writer cannot replace it, including while another write or erase is in progress. `lt:saved` means the write completed. After a successful physical BOOT confirmation and NVS save, the display shows `OPGESLAGEN`, `AUTOMATISCH`, `HERSTARTEN` for at least three seconds and the main loop restarts the ESP once. Release BOOT first. The restart waits while a Mission, replay, upload or server pairing is active, and no new control starts while it is pending. A disconnect does not cancel the saved state or the pending restart. Status remains readable as `lt:saved` during the grace period. Ordinary trusted startup, errors, cancellation and revocation do not schedule a restart. The physical confirmation must finish before the 15-minute bootstrap expires. The iPhone should reconnect to the trusted service after about five seconds. A request does not prove delivery. On receipt of `lt:saved`, stop polling and close the temporary connection. Run `python3 -B tests/check_trust_lifecycle.py` alongside the host tests.

## Mission POST transport (compile only)

`JETPACK_MISSION_SYNC` exposes `benchTLS::postRaw` for staging append and
finalize only. No caller, upload trigger or discovery request is enabled.
The caller supplies trusted headers, a device token and fresh UTC. The client
uses pairing's certificate callback, a 7000 ms timeout and no redirects.
It accepts binary bodies and requires a complete text response with room for
a terminator. Fixed-length and chunked responses that fill the buffer are
rejected even if the client reports completion. A returned HTTP status is
not a verified receipt.

From `firmware`, run the synthetic client without a network or device:

```sh
build_dir=$(mktemp -d "${TMPDIR%/}/jetpack-transport.XXXXXX")
clang++ -std=c++17 -Wall -Wextra -Werror -pedantic -fno-exceptions -fno-rtti tests/mission_transport.cpp -o "$build_dir/test"
"$build_dir/test"
```

## Trusted diagnostics log

For a failed Mission POST open, `19` and legacy `20` report the same result,
not two attempts or proof of a TLS failure. Before cleanup, `38` records
transport errno and `39` the ESP-TLS result. Zero means no code retained,
not success; `-1` means unavailable. Only nonzero values are recorded for
`40` (signed mbedTLS code) and `41` (verification flags). These snapshots
do not retry the request. The synthetic transport test above exercises
populated, empty and unavailable error details.

After Security2 has authenticated an actual saved trusted session, `log:0` returns the oldest records and `log:<cursor>` returns records at that positive decimal cursor. Each response is ASCII with no newline: `D1:<first>:<next>:<end>` followed by at most five `;<seconds>,<id>,<detail>,<freeKiB>,<largestKiB>` records. `seconds` wraps at 65536. Memory values saturate at 255 KiB. `next` is exclusive, and `end` is the current exclusive sequence. An empty result has `first=next=end`. A stale cursor returns `ERR`. `logclear` returns `CLEARED` and invalidates earlier cursors. The ring holds 100 records in less than 1024 bytes of RAM.

Events cover boot, BLE and Wi-Fi transitions, trusted-session authentication, GPS fix changes, GPX playback, local pairing, worker failures, and HTTPS/TLS/HTTP outcomes. Errors and status codes are numeric. The log contains no credentials, addresses, network names, coordinates, payloads, identifiers or raw error text. Bootstrap BLE sessions cannot read or clear it, and disconnect invalidates the active encrypted session.

Event IDs are fixed: `1` boot, `2`/`3` BLE up/down, `4` trusted, `5`/`6` Wi-Fi up/down, `7`/`8` GPS fix/lost, `9`/`10` GPX start/stop, `11` pair received, `12` accepted, `13` rejected, `14` task start, `15` task failed, `16` worker entered, `17` prepare failed, `18` HTTPS open, `19` open error, `20` TLS error, `21` HTTP write, `22` write error, `23` HTTP status, `24` read error, `25` response transport accepted, `26` response transport rejected, `27` pairing failed, `28` pairing expired, `29` proof sent, `30` cancelled, `31` Wi-Fi connect request, `32` Wi-Fi error, `33` HTTPS connected, and `34` TLS verify flags.

Only at creation, allow up to five seconds of positive clock skew. Local pairing still ends within 300 seconds of starting or at the server deadline, whichever comes first. Expired replies remain invalid. Status and signed confirmation use the exact server timestamp.

For a rejected HTTP 201 pairing reply, event 27 first records the first failed check: `1` clock, `2` schema, `3` expired, `4` more than 305 seconds away, `5` code, `6` fingerprint, `7` ID, or `8` secret. If `expiresAt` parsed, a second event 27 records `1000000 + delta`, where `delta` is `expiresAt - firmware UTC` clamped to ±86400 seconds. The generic terminal event 27 has detail `0`. These details contain no absolute time or secret.

Boot events `35` and `36` report PSRAM total and free KiB; `37` reports map placement (1 external, 0 internal, -1 unavailable). The other memory columns are internal 8-bit heap measurements. The one-second USB heartbeat does not enter the ring. GPS fix changes are coalesced to at most one event per 30 seconds; short changes may be omitted. This does not throttle GPS acquisition.

After restart, saved mode needs neither BOOT nor a Wi-Fi association. It advertises `PROV_JPT` followed by the saved eight-character ID and uses the saved Security2 verifier. It reports `lt:trusted`, draws no QR, remains available past the bootstrap timeout, and leaves GPS processing in the normal loop. If Wi-Fi is still unconfigured, the authenticated BLE service remains available for later Wi-Fi provisioning. After saving Wi-Fi, restart Jetpack before attempting a separate web link: the firmware checks for a saved network at startup, not during the provisioning session.

To revoke only local phone trust, enter idle live mode and hold BOOT for five seconds. The TFT then asks `VERWIJDER TELEFOON?`. Release BOOT and press it again within ten seconds to confirm. Releasing after the initial hold does not delete anything. A timeout or server pairing cancels the prompt. This removes only `jp_trust/record`; it does not erase Wi-Fi, tracks, replay visits, or server state. Forgetting the Jetpack on the phone is a separate action and does not revoke the verifier on the Jetpack.

Temporary staging bench only: use iOS debug build 19 with automatic date and time, saved Wi-Fi and the matching P4 web/API/gateway deployment. In live GPS mode, choose Link Jetpack over authenticated BLE (`pc:1`). The phone supplies UTC for certificate checks. Enter the eight digits shown by the device on the staging website. Approve on the web, compare the six digits on both screens, then release and press BOOT only if identical. Otherwise cancel in the app. Finish enrollment explicitly on the website; `ps:proof` does not mean enrolled. No sync authorization is issued. Do not start replay during pairing. A reset loses the RAM-only signing key but does not remove a server record. Use only a disposable test identity. No eFuse, flash layout or persistent key changes.

Send one command per line at 115200 baud with a newline or carriage return:

The bench starts one Security2 BLE session automatically when it is unpaired and in live mode. A saved network produces `MODE_SAVED`; an unconfigured bench produces `MODE_PROVISIONING`. The proof has eight independent uppercase letters. The display groups them as `XXXX XXXX`, while SRP and the QR use the same eight letters without the display space. The canonical QR payload is `JP:<4 uppercase hex>:<8 uppercase letters>`.

BLE lifecycle diagnostics use fixed serial labels only: `BLE_CONNECTED`, `BLE_DISCONNECTED`, `SECURITY_OK`, `SECURITY_INVALID`, `SECURITY_MISMATCH`, `FIRST_STATUS`, `EXPIRED` and `SETUP_ERROR`, along with the mode labels above. They never include credentials, QR contents, addresses, network names, GPS coordinates, payload bytes or raw errors. The service expires after 15 minutes, clears the QR view and returns to the normal splash/status view. Security2, the one-session-per-boot guard and BOOT gating for local trust confirmation remain in force.

- `sim` starts a synthetic five-metre-per-tick ride in RAM without a time limit. `pause` and `resume` exclude movement during a pause. `stop` ends the simulation; send `sim` again to start fresh.
- `gps` returns to the live display. GPS diagnostics continue during simulation. Simulated points never establish a fix or enter a real track.
- `flash` repeats the read-only startup report in bytes. `DEFAULT` identifies the original dual-slot SPIFFS layout. `FAT16M` identifies the 16 MiB profile with two 3 MiB OTA slots and a 0x9E0000-byte FAT partition. `BLOCKED` means unknown or different. This checks capacities and offsets, not free space or safe persistence.

For the verified 16 MiB bench module, select **ESP32S3 Dev Module** → **Flash Size: 16MB (128Mb)** and **Partition Scheme: 16M Flash (3MB APP/9.9MB FATFS)** (Arduino ESP32 4.0.0). Leave full erase disabled. Changing partitions moves the second slot and replaces the data area; this is not a production migration. Do not switch devices with unsynced data. The sketch does not format the filesystem.

In `sim`, the centred Delta rides a repeating six-leg loop on a fixed synthetic map (40 m between centres, not real JetGrid data). Teal cells represent prior visits. The cyan rim arrow and white distance target the same closest exposed edge point, not total ride distance. The map turns with the heading. Pause freezes the recorded location while the virtual rider continues. Check colour order, contrast, clipping and GPS reception during redraws on the physical panel.

The cyan trail accumulates completed segments in a 48-bit RAM mask across laps. Starting a new simulation clears it. The renderer targets four phases per one-second sample with eased camera turns and transparent range text. It can lag by up to three phases. The nearest edge can still change suddenly. No extra fixes are generated.

`NO SYNC` is literal: no persistent track storage, sync, Wi-Fi setup or hardware acceptance in this sketch.

## Authenticated BLE replay upload

After the existing Security2 `jp-debug` session has returned `status`, the upload wire values are ASCII with no newline. `b:<count>:<sparks>:<sectors>:<crc32>` starts a RAM upload. `d:<decimal byte offset>:<lowercase hex bytes>` writes 1 to 64 bytes at the next offset. `e` validates the complete replay payload and leaves it loaded but stopped. `x` discards it. A request accepted by the main-loop mailbox returns `QUEUED`; an occupied mailbox returns `BUSY`. Poll `?`: it returns `WAIT` while a request is pending or in the loop, then `OK:<decimal cumulative received bytes>` after `b`, `d`, `e` or `x`, or `ERR` after rejection. Counts, offsets, CRC, ordering, payload length and replay contents are bounded and validated. Uploads expire after 30 seconds without activity. An active ride blocks a new upload; a stopped route may be replaced. Replay upload is BLE-only. Serial retains diagnostics and local playback controls but does not accept route data.

The host bridge uses the same upload mailbox and loop as the BLE path. Compile it from `firmware` and pipe newline-framed wire requests into it:

```sh
clang++ -std=c++17 -Wall -Wextra -Werror -pedantic -fno-exceptions -fno-rtti tests/ble_bridge.cpp -o /private/tmp/jetpack-ble-bridge
printf 'b:2:1:1:00000000\n?\n' | /private/tmp/jetpack-ble-bridge
```

The bridge prints one newline-framed response per input request. Its protocol values are the same no-newline ASCII values used by `jp-debug`.

## BLE playback (same sketch)

An authenticated companion prepares the bounded replay payload and transfers it through `jp-debug`. Route shapes remain sensitive. Never publish tracks or payloads. Host tests use generated synthetic data only. The retired USB GPX sender and parser are no longer part of the firmware workflow.

Transfer loads the route into RAM without starting playback. Select **Play loaded route** (`ride`) to replay it at original timing. Travel points up. The map, trail and rim arrow turn together under upright labels and the white and mint Delta. Its orange and yellow flame appears from 0.6 m/s during playback or while `sim` runs. Stops hold the last usable course, initially north. Speed is derived between samples. The large number measures the nearest exposed Spark edge indicated by the rim arrow; the footer shows total distance and independent Spark/Sector counts. The screen targets 4 Hz. Segment breaks and gaps over five seconds hold position without linking or counting movement. `pause` freezes playback, `resume` continues, `stop` holds the frame, `gps` restores live diagnostics.

The map continues behind the upright Dutch compass marks (red N, white O/Z/W). Three dots per quadrant mark 22.5-degree steps, with a larger diagonal dot. They follow the replay course, not the physical orientation of the device. The cyan arrow stays inside the compass. Bilinear sampling softens the rotating grid and trail while keeping labels sharp.

Replay Sparks start midnight blue if unexplored or steel blue if saved for this same route. Riding through a saved Spark turns it purple. New discoveries stay emerald green until the next ride, even on a second crossing. Replay the same route without resetting to compare visits.

`reset` returns to GPS and clears both bench visit histories, not device settings or the RAM source. Send `ride` again for a blank start. Without reset, the last replay's first-touch counts and payload CRC survive in NVS; reload the same route after power loss. A different replay replaces this single slot. The separate `sim` loop also persists visited cells, not the trail. No Mission import or sync.

Limits: 2200 samples, 512 combined cells and 24 hours. Compile `tests/replay.cpp`, then run `JETPACK_HOST=<executable> python3 -B tests/check_ble_replay.py` from firmware for synthetic BLE upload and playback coverage. The test reaches 10 km, pauses, resumes to the end, rejects BLE reset and checks the local reset path.

## Wiring and build

Use the existing ESP32-S3 prototype, not the compact custom-PCB proposal. Keep USB disconnected while changing wiring. The purchased NEO6MV2 carrier is advertised by its retailer for 3.3–5 V input; this bench setup uses 3.3 V.

| GPS carrier | ESP32-S3 | Purpose |
|---|---|---|
| VCC | 3V3 | Carrier supply |
| GND | GND | Shared ground |
| TXD | GPIO4 | GPS data into the ESP32 |
| RXD / PPS | Unconnected | Not needed for receive-only test |

Receiver UART1 uses 9600 baud, 8N1, RX GPIO4 and no TX pin on a freshly constructed UART. The GPS baud rate is an initial receiver assumption; a red power/status LED does not establish a working data link. Existing TFT remains DC9, CS10, MOSI11, CLK12, RST13. RGB GPIO48 is explicitly switched off and no longer pulsed.

An incomplete NMEA frame expires after two seconds without another UART byte. A late newline cannot turn a frame buffered before the silence into a fresh GPS fix. The next `$` starts a new frame immediately, including when the millisecond clock wraps.

Open `Jetpack/Jetpack.ino` in Arduino IDE; select **ESP32S3 Dev Module**, **Flash Size: 16MB (128Mb)** and **PSRAM: OPI PSRAM** for the N16R8 module, then choose the existing USB-to-UART programming port. Compilation verified with `esp32:esp32:esp32s3`, Espressif core **4.0.0**, Adafruit GC9A01A **1.2.0**, GFX **2.0.1**, BusIO **1.17.4**. Existing packages were not changed. Default CLI board options were tested; this does not assert a GUI selection or physical upload.

At startup, the packed 240x240 map raster allocates from PSRAM first. The firmware falls back to the internal heap when PSRAM is absent and leaves map drawing disabled if neither allocation succeeds. The startup report includes the measured PSRAM total, current free bytes and map placement. `simmap::ready()`, `simmap::placement()`, `simmap::psramTotal()`, `simmap::psramFree()` and `simmap::internalBytesSaved()` expose the values for later BLE diagnostics. On N16R8, successful PSRAM placement keeps all 28,800 map bytes out of internal RAM.

Serial Monitor: **115200 baud**. The heartbeat separates accepted GGA/RMC/GSV sentences, ignored unsupported frames with valid checksums, and errors (including malformed or out-of-sequence frames). No raw NMEA or coordinates are logged.

`USED` (serial `satellites`) is the latest GGA count, expiring after two seconds independently of void RMC. `VIEW` and `PEAK` show the last complete legacy GSV cycle's reported satellites in view and strongest reported C/N0 in dB-Hz. These expire after five seconds. `--` means unavailable, not zero. GSV never establishes a position. Synthetic sketch tests failed before counter separation, sky reporting and independent display counts respectively, then passed. v0.3.1 target build: 352953 bytes program, 24752 bytes globals.

## Status meanings

- `NO GPS DATA`: no UART bytes received since boot.
- `GPS DATA INVALID`: bytes are arriving but no fresh supported, checksum-valid GPS sentence is available. This can also mean unsupported message types only; check baud/wiring/receiver configuration.
- `GPS SEARCH`: fresh supported GPS messages, no valid position.
- `GPS FIX`: fresh position accepted by the parser, not independent proof of geographic accuracy.
- `GPS DATA LOST`: no UART bytes for at least two seconds after earlier data. Counter totals do not reset.

The display shows the same status and satellite count, updating its central status area only when these change. The perimeter animation remains a liveness indication. This is diagnostic bench firmware, not a Mission recorder, BLE provisioning app or complete navigation firmware.

## Verification evidence

Before edits, both original Mac firmware test programs passed under strict C++17. After GitHub history synchronization, the full existing firmware host suite and all 22 Swift package tests passed. Original local iOS changes and unrelated unpublished commits were preserved.

Genuine vertical RED → GREEN slices were observed before each corresponding implementation:

1. RGB-off assertion failed against the original pulse, then passed after explicit startup black and removal of loop pulsing.
2. Actual-sketch harness failed for missing First Fix startup diagnostic, then passed for USB115200, UART1 RX4/9600/no-TX and periodic no-data heartbeat.
3. Injected synthetic checksum-valid no-fix GGA failed to report searching, then passed after bounded framing/parser integration.
4. Searching status was missing from TFT calls, then passed after status rendering with unchanged-state redraw suppression.
5. UART silence after a synthetic valid fix incorrectly reported searching, then passed with explicit data-loss status and expired fix.
6. An overflowed frame incorrectly accepted an embedded fresh frame before the newline, then passed after discard-through-newline handling.
7. Embedded CR corruption was silently removed, then passed after preserving control bytes for parser rejection.

Additional post-implementation regression coverage checks fragmented messages, checksum rejection, byte/message counter rollover, two-second expiry across clock rollover, one-second Serial scheduling across rollover, fixed maximum UART work per loop and absence of raw coordinate logs. These are regression checks, not retroactively claimed test-first evidence.

`Jetpack/GpsParser.h` is a deliberate byte-identical copy of `gps/gps.hpp` so Arduino IDE can compile the sketch independently of parent-directory include rules. Check identity when updating either file:

```sh
cmp gps/gps.hpp Jetpack/GpsParser.h
```

Run from `firmware` on macOS, using a job-owned scratch directory:

```sh
build_dir=$(mktemp -d "${TMPDIR%/}/jetpack-host.XXXXXX")
for src in tests/*.cpp gps/tests/*.cpp wifi/tests/*.cpp; do
  exe="$build_dir/$(printf '%s' "$src" | tr '/' '_')"
  clang++ -std=c++17 -Wall -Wextra -Werror -pedantic -fno-exceptions -fno-rtti "$src" -o "$exe"
  "$exe"
done
```

The original First Fix GPS integration/framer tests also passed AddressSanitizer and UndefinedBehaviorSanitizer. Indoor testing confirmed UART reception and the GPS search display, not an outdoor fix. The mission simulation and flash report still need physical verification.
