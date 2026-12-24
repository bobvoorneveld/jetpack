# Jetpack — your personal exploration compass

On your way home, you notice a street across the canal that is still blank on your map. Do you cross the bridge today? Take the detour or save it for next year. Your discoveries are yours to keep.

Jetpack encourages movement and curiosity, not competition. Walk, ride, roll or paddle. The idea is to explore without a car, but you decide which trips count. There are no leaderboards, prescribed routes or streaks to maintain. Everyone starts with a blank map, without historical imports.

**Status:** design and local iOS prototype. No public app release yet.

## JetGrid

Two independent layers of regular hexagons use Web Mercator and axial coordinates. Both origins are at the Martinitoren in Groningen (53.21938073° N, 6.56821468° E).

- A **Sector** is a large hexagon, roughly the area of a Squadrat.
- A **Spark** is a small hexagon, roughly the area of a Squadratinho. There is no finer layer.
- An **Island** is a connected group of visited cells that share edges on one layer.
- A **Galaxy** is the proposed largest connected core of an Island. A core cell and all its immediate neighbors must have been visited. A narrow bridge can join two Islands without connecting their cores. Compute Galaxies separately for each layer.
- A **Mission** is a recorded trip. Your **Universe** is your personal map across both layers.

One Sector has the projected area of 64 Sparks. This is an area ratio, not a nesting rule. Both layers follow the original track. You never need to fill a Sector with Sparks to discover it.

## How a Mission works

1. Start, pause, resume and stop manually. No movement-based auto-pause. Only active recording counts.
2. Save the original track locally. Connect consecutive valid GPS fixes within each uninterrupted segment. Count every cell touched by the line, even at a corner or edge, including cells with no fix inside. Never bridge pauses or trips. The signal-loss policy still needs field testing.
3. On the selected layer, find the nearest unexplored cell, even behind you. Show distance to its nearest edge and point toward its center alongside a small honeycomb map. This is a bearing, not a route.
4. Keep discoveries available offline across restarts. The planned sync service will upload periodically, preserve original tracks and show both maps privately. Retrying an upload must not duplicate a trip.

## First field test

Walk a block offline. Cross a Spark between fixes, pause, move and resume. Check that the Spark counts but the jump during the pause does not. Restart offline and check the map. Once sync is available, upload twice and compare both layers with the server.

## Architecture and contributions

The iPhone app works independently of dedicated hardware. Jetpack Lite will connect an ESP32-S3 to the phone via Bluetooth. Jetpack Pro will use a cellular LilyGO board. The planned monorepo covers iOS, shared Swift logic, a Hummingbird API backed by PostgreSQL/PostGIS, and firmware.

Use English for code, commits, issues and documentation. English is the app’s source language, with Dutch localization. Test all clients with the same synthetic traces, especially corners, edges, pauses and overlapping trips. Never commit personal location data or credentials.

[Roadmap and issues](https://github.com/bobvoorneveld/jetpack/issues) · [MIT license](LICENSE)
