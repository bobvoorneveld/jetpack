#include "BenchHarness.h"
#include "../Jetpack/Jetpack.ino"
int main() {
  setup(); loop();
  if (red || green || blue) { puts("FAIL: RGB LED must remain off"); return 1; }
  std::printf("Expected GPIO48, got GPIO%d\n", pin);
  auto& screen = *Adafruit_GC9A01A::probe;
  if (SPI.clk != 12 || SPI.data != 11 || screen.dc != 9 || screen.cs != 10 || screen.rst != 13) {
    puts("FAIL: missing single-side SPI display configuration"); return 1;
  }
  assert(screen.title && screen.version && screen.triangles >= 2 && screen.dots >= 12);
  puts("PASS: display pinout and splash drawing commands");
  return pin != 48;
}
