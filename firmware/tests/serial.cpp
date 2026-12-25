#include "BenchHarness.h"
#include "../Jetpack/Jetpack.ino"
int main() {
  setup();
  assert(Serial.baud==115200);
  if (!contains(Serial.text,"v0.3.1 First Fix")) {puts("FAIL: missing First Fix startup diagnostic");return 1;}
  assert(HardwareSerial::probe && HardwareSerial::probe->rx==4 && HardwareSerial::probe->tx==-1);
  assert(HardwareSerial::probe->number==1 && HardwareSerial::probe->baud==9600);
  assert(HardwareSerial::probe->config==SERIAL_8N1);
  Serial.text.clear();
  loop();
  assert(contains(Serial.text,"NO GPS DATA"));
  assert(contains(Serial.text,"bytes=0"));
  assert(contains(Serial.text,"fix=no"));
  Serial.text.clear(); clockNow=2000; loop(); assert(Serial.text.empty());
  clockNow=2500; loop(); assert(contains(Serial.text,"NO GPS DATA"));
  assert(red==0 && green==0 && blue==0);
  clockNow=UINT32_MAX-500; loop(); Serial.text.clear();
  clockNow+=999; loop(); assert(Serial.text.empty());
  clockNow+=1; loop(); assert(contains(Serial.text,"NO GPS DATA"));
  puts("PASS: First Fix startup, RX4/9600, USB115200 and periodic privacy-safe heartbeat");
}
