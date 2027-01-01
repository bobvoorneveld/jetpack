# Jetpack iPhone companion

The bike computer records routes. The iPhone app reads the private map and manages the device. It does not record GPS routes. Location access is limited to showing the current position while the app is open.

Upgrades keep existing Missions recorded by older app versions readable on the map ([#68](https://github.com/bobvoorneveld/jetpack/issues/68)). Do not delete the app or its local data during an upgrade test. Confirm that the old trail, Sparks and Sectors still appear, then check that backgrounding the app removes the live position and does not extend the stored Mission.

If the Mission store cannot be read or decoded, the app reports the load failure and disables **Start over**. It leaves the store untouched so a recoverable or older file cannot be deleted as an apparently empty map. A failed reset also leaves the current map and Mission store unchanged and reports the failure.

## Companion navigation

**Explore** keeps the map, layer selection and map style. In Debug builds, open **Jetpack debug** from the Explore menu even when offline. The raised **Jetpack** button stays disabled in this version. A saved pairing alone does not establish a live connection.

**Rides** lists local Missions by start time, newest first, with a GPS point count across segments. Points without a Mission ID still contribute to the map but do not create rides. Switching tabs stops map location updates while Rides is visible and never rewrites or uploads the track file. An unreadable store shows an error rather than an empty list.

Run `swift test -j 1 --filter CompanionTests` for navigation state, local ride summaries, reset handling and English/Dutch labels. Check tab layout, VoiceOver and sheet presentation separately on iOS.

## Verify on macOS

From `apps/ios`, run `swift test -j 2` for the package tests. These do not build the complete iPhone app. Open `Jetpack.xcodeproj` in Xcode and build the `Jetpack` scheme separately. Keep signing overrides local. Installation and physical testing are separate steps.

Build 26 searches for saved Jetpacks when the sheet opens, without requesting camera access. **Add Jetpack** opens the QR scanner from idle, failed and device-list states; an unsupported or denied camera falls back to manual display-code entry. The QR result triggers a fresh Bluetooth discovery and connects only when the advertised name exactly matches the QR identity. After an explicit QR or manual add reaches an authenticated `lt:open` bootstrap status, local enrollment starts automatically once for configured firmware (`setup:0 wc:1`) or new firmware (`setup:1 wc:0`). It never starts for saved reconnects, stale callbacks, cancellation, or later status polls. Compare the six physical BOOT digits and cancel on any mismatch. There is no Remember action and no automatic server pairing.

Wi-Fi setup is optional. For new firmware it becomes available after local trust is verified and remains accessible later; choosing to wait does not affect local enrollment or saved reconnect.

## Hardware replay (Debug only)

Use the [round display firmware](../../firmware/README.md), not the separate GPS or Wi-Fi experiments. Connect over Bluetooth, choose a timestamped synthetic GPX in Files, wait for the transfer confirmation, then select **Geladen route afspelen** in the Dutch UI. **Start simulatie** is a different action. The transfer uses Bluetooth, not Wi-Fi, and is limited to the first 10 km. Check pause, resume, stop and the end state on the device. Never publish tracks, pairing codes or diagnostic screenshots.

Bluetooth access, Wi-Fi association and account enrollment are separate. A successful replay does not verify bike recording, server upload or account ownership. See [the contributor guide](../../AGENTS.md) for handoff requirements.

## Local trust restart

Both discovery paths require a matching local name in the Bluetooth advertisement. A cached name alone no longer creates a row. If iOS supplies no local name, repeat the scan. Verify that distinct advertised Jetpacks remain visible; the SDK indexes by name and cannot distinguish identical names.

Build 25 also checks the newly queued key if a status request times out or the Bluetooth transport drops while waiting for confirmation. This is not a successful pairing until the exact saved Jetpack authenticates again. The app does not resend enrollment or bypass BOOT. Test on hardware with Wi-Fi disconnected, compare both codes locally, confirm with BOOT and wait for verified trust without a manual search.

Saved Jetpacks is also available while disconnected, after a failed connection and in the device list. Forgetting a key requires confirmation and only affects this iPhone. Wait for automatic restart recovery to finish before managing keys.

Build 26 performs local enrollment over authenticated bootstrap Bluetooth even with `WiFi:off`. Configured firmware (`setup:0 wc:1`) and new firmware (`setup:1 wc:0`) must offer `lt:open`. Compare all six digits locally and press BOOT only on a match. This does not link a server account.

Build 27 also checks for a saved pairing when the 45-second enrollment deadline expires after `QUEUED` without a final status. It uses the same bounded reconnect attempts, never resends enrollment and does not infer trust from a timeout. Explicit cancellation prevents this recovery. To check for timing issues, repeat fresh QR/BOOT enrollment with the sheet open and record whether trust is verified without reopening it. Test saved reconnects separately.

Firmware 0.5.13 restarts about three seconds after it saves local trust. Keep the Jetpack sheet open. Build 23 ends the bootstrap connection when it receives authenticated `lt:saved`, waits five seconds, then searches again for the exact newly saved device. It retries discovery or transport failures twice. Controls stay disabled until a Security 2 session returns `lt:trusted`.

Automatic reconnect never falls back to QR pairing and never removes the saved credential. Closing the sheet or starting another search cancels pending restart work. If all three attempts fail, use **Find Jetpack** to start a new attempt.

## Diagnostics

For a failed Mission sync connection, D1 events `19` and `20` repeat one open result. They do not prove a TLS failure. Newer firmware also reports transport errno (`38`) and the ESP-TLS result (`39`). Zero means no code was retained, not success. `-1` means unavailable; `259` (`0x103`) for `39` indicates an invalid TLS error handle. The mbedTLS error code (`40`) and verification bitmask (`41`) appear only when nonzero.

Run `swift test -j 1 --filter diagnostic` to check older and mixed D1 pages, signed 32-bit details, English and Dutch labels, and rejection of unknown IDs or malformed records. SwiftPM on macOS reads the source translations. Hosted iOS tests read both languages directly from the Jetpack app bundle.

Debug builds show a Diagnostics section only for a saved Jetpack whose encrypted BLE session has returned `lt:trusted`. It uses the existing `jp-debug` channel and does not require Wi-Fi. Fetching starts with `log:0`, follows ordered pages of at most five typed records, freezes the initial end sequence, ignores newer events, and stops at 100 records. The app rejects non-ASCII, malformed, stale, old-firmware, and timed-out responses. It never displays raw firmware text. The sanitized records can be copied or shared as a text file. Clearing the device log requires confirmation and only succeeds on an exact `CLEARED` reply.
