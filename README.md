# Jetpack — your personal exploration compass

On your way home, you notice a street across the canal that is still blank on your map. Do you cross the bridge today? Take the detour or save it for next year. Your discoveries are yours to keep.

Jetpack encourages movement and curiosity, not competition. Walk, ride, roll or paddle. The idea is to explore without a car, but you decide which trips count. There are no leaderboards, prescribed routes or streaks to maintain. Everyone starts with a blank map, without historical imports.

**Prototype, not a public release.** The source is open; your map is private. The iPhone app and the round bike computer are being tested. The dashboard draws Missions stored for the signed-in account. A recording kept only on the device will not appear until it has been uploaded and finalized. Connecting to Wi-Fi alone does not link an account or sync rides.

**Local pairing (bench test).** In [the iPhone app](apps/ios/README.md), choose **Add Jetpack** and scan the QR code on the unpaired [bike computer](firmware/README.md). Compare all six digits on both screens. Press BOOT only if they match; otherwise cancel. Keep the app open while Jetpack restarts and the phone verifies the saved connection. Wi-Fi can wait. This does not link a web account or upload a Mission.

**Bench diagnostics.** On the N16R8 bench board, use OPI PSRAM with the existing [flash layout](firmware/README.md). After a failed server link, keep the board powered and fetch the log in Jetpack debug on the trusted iPhone. No server connection is needed. The last 100 events are held in RAM only; restarting discards them. Review the report before sharing it privately.

## Start here

Imagine recording a bike ride. You press Start, take a detour, pause for a ferry and resume on the other side. That trip is one **Mission**. Your private map, the **Universe**, gains the hexagons you touched while recording. The ferry crossing stays blank. The compass points to the closest place you have not explored, not to a prescribed destination.

| If you want to… | Start with… |
| --- | --- |
| View saved Missions | [Vue and TypeScript web app](apps/web/README.md) — private routes, Sparks and Sectors; requires matching [API](apps/api/README.md) and [gateway](infra/staging/README.md) routes |
| Understand accounts | [Swift Hummingbird API](apps/api/README.md) — PostgreSQL, email login and passkeys |
| Explore the electronics | [GPS parser](firmware/gps/README.md) and [Wi-Fi bench](firmware/wifi/README.md) — separate experiments, not a combined release |
| Follow the prototypes | [iPhone companion](https://github.com/bobvoorneveld/jetpack/pull/71) and [ESP32-S3 replay](https://github.com/bobvoorneveld/jetpack/pull/70) — check the PRs for availability on your branch |
| Understand device ownership | [Pairing specification and model](docs/pairing/README.md) — not a live enrollment service |
| Authenticate an enrolled device | [API challenge exchange](apps/api/README.md#device-access-p3-29) and [gateway](infra/staging/README.md) — a short-lived device session and its enrollment UUID, not a user login or map sync |

### A first test without hardware or an account

From the repository root, use Python 3 to run the pairing model. It checks cases such as an expired invitation or a second person trying to claim a device. No phone, database or network connection is needed.

```sh
cd docs/pairing
python3 -B -m unittest discover -s .
```

## JetGrid

Two independent layers of regular hexagons use Web Mercator and axial coordinates. Both origins are at the Martinitoren in Groningen (53.21938073° N, 6.56821468° E).

- **Sectors** show the bigger picture. **Sparks** show the finer detail.
- An **Island** is a connected group of visited cells that share edges on one layer.
- A **Galaxy** is the largest edge-connected group of visited cells that each have six visited neighbors. A narrow bridge can connect two areas without connecting their cores. Each layer has its own Galaxy.

One Sector has the projected area of 64 Sparks. This is an area ratio, not a nesting rule. Both layers follow the original track. You never need to fill a Sector with Sparks to discover it.

## Mission rules and planned sync

1. Start, pause, resume and stop manually. No movement-based auto-pause. Only active recording counts.
2. Save the original track locally. Connect consecutive valid GPS fixes within each uninterrupted segment. Count every cell touched by the line, even at a corner or edge, including cells with no fix inside. Never bridge pauses or trips. The signal-loss policy still needs field testing.
3. On the selected layer, aim at the nearest point on the boundary of an unexplored cell. Measure distance to that same point, even when it is behind you. This is a bearing, not a route.
4. Jetpack Lite is designed to record offline using its own GPS. The planned phone controls start three independent actions over Bluetooth: link the device, upload Missions or fetch the latest map. The device uses Wi-Fi to talk to the hosted service. Keep local tracks until the server confirms receipt. Retrying must not duplicate a trip.

## Planned field test (requires durable offline recording)

Walk a block offline. Cross a Spark between fixes, pause, move and resume. Check that the Spark counts but the jump during the pause does not. Restart offline and check the map. Once sync is available, upload twice and compare both layers with the server.

## Architecture and contributions

The bike computer is the intended sole recorder of new Missions. The iPhone is a companion for viewing the map, managing the device and initiating sync. [Retiring the prototype phone recorder](https://github.com/bobvoorneveld/jetpack/issues/68) must preserve existing Missions. Playing a GPX sample on the device is a test, not a Mission or proof of durable recording. The managed service will keep original tracks and rebuild the private map; the bike computer will not need to download your track history.

Read the [contributor guide](AGENTS.md) and [verification guide](https://github.com/bobvoorneveld/jetpack/blob/main/docs/verification.md) before making changes.

Use English for code, commits, issues and documentation. English is the app’s source language, with Dutch localization. Test all clients with the same synthetic traces, especially corners, edges, pauses and overlapping trips. Never commit personal location data or credentials.

[Roadmap and issues](https://github.com/bobvoorneveld/jetpack/issues) · [MIT license](LICENSE)
