# First Fix — host-tested GPS component

Include `gps.hpp` with C++17 enabled. Keep one `gps::Parser` per receiver, owned by a single task. No Arduino, heap allocation, exceptions or I/O required by the parser.

```cpp
gps::Parser receiver;
// In the UART task, pass one complete sentence and its local arrival time:
bool accepted = receiver.feed(line, now_ms);
// Poll even during UART silence:
gps::Fix sample = receiver.read(now_ms);
```

`accepted` means a supported message was processed, not that a position exists. Check `sample.valid` before using signed decimal latitude/longitude. Zero satellites can also mean unavailable. Optional altitude (meters above mean sea level), speed (km/h) and course over ground (degrees true) are absent when unknown. Course requires at least 1 knot; never use it as stationary heading.

- GP/GN GGA and RMC only. Supply `$...*HH` with uppercase XOR checksum, optionally terminated by CR, LF or CRLF. Buffer at most 80 printable bytes plus CRLF; discard overflowing lines through the next newline. At most 20 fields. No partial sentence buffering.
- GGA quality 1–5, 0–99 satellites, altitude −1000 to 20000 m; active RMC with absent mode or A/D/F/R/P, speed below 1000 knots and course in [0, 360). These are application limits. GGA quality zero with satellite count or RMC V clears the fix immediately. Malformed or unsupported messages do not refresh it.
- Use increasing local 32-bit milliseconds, polling regularly across rollover. Position expires after 2000 ms without either valid sentence. GGA and RMC extras expire independently at 2000 ms. Latest arrival wins; UTC/date and unused fields are not validated or used for epoch matching. Do not feed queued historical data as live input.

## Synthetic host tests

From this directory:

```sh
out=$(mktemp -d)
g++ -std=c++17 -Wall -Wextra -Werror -pedantic -fno-exceptions -fno-rtti tests/test.cpp -o "$out/test"
"$out/test"
"$out/test" expiry
```

## Still required on the bench

Check the actual carrier supply and UART logic levels, wiring, baud rate and sentence format. Build with the target ESP32 toolchain, integrate bounded UART framing and display updates in the Mac firmware, verify antenna placement and an outdoor fix, then check motion and signal loss. Host results are not hardware evidence.
