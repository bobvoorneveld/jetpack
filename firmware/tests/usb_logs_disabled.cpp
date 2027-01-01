#include "BenchHarness.h"
#include "../Jetpack/Jetpack.ino"
int main() {
  setup(); loop(); Serial.text.clear();
  Serial.input="logs\r\n";
  for (int i=0;i<8;++i) loop();
  assert(Serial.text.empty() && Serial.writes==0);
  puts("PASS USB logs disabled");
}
