#include <cstdio>
#include "../Jetpack/Pulse.h"
int main() {
  for (unsigned t = 0; t < 3000; ++t) {
    auto c = pulse(t);
    if (c.red || c.green != c.blue || c.blue < 2 || c.blue > 48 ||
        c.blue != pulse(t + 3000).blue || c.blue != pulse(3000 - t).blue ||
        (t < 1500 && pulse(t+1).blue < c.blue)) return 1;
  }
  if (pulse(0).blue != 2 || pulse(1500).blue != 48) {
    puts("Expected a cyan pulse from 2 to 48"); return 1;
  }
  puts("PASS: cyan, 3 second period, symmetric fade, brightness 2..48");
}
