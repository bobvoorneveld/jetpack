#include "BenchHarness.h"
#include "../Jetpack/Jetpack.ino"
std::string sentence(const std::string& body) {
  unsigned checksum=0; for (unsigned char c:body) checksum^=c;
  char suffix[8]; std::snprintf(suffix,sizeof suffix,"*%02X\r\n",checksum);
  return "$"+body+suffix;
}
int main() {
  setup(); clockNow=1000;
  HardwareSerial::probe->incoming=sentence("GPGGA,120000,,,,,0,03,99.9,,,,,,");
  loop();
  if (!contains(Serial.text,"GPS SEARCH")) {puts("FAIL: a valid no-fix GPS sentence must report searching");return 1;}
  assert(contains(Serial.text,"satellites=3"));
  assert(contains(Serial.text,"accepted=1"));
  assert(contains(Serial.text,"fix=no"));
  bool displayed=false;
  for (const auto& text:Adafruit_GC9A01A::probe->text) displayed|=text=="GPS SEARCH";
  if (!displayed) {puts("FAIL: GPS searching status is missing from the round screen");return 1;}
  const int clears=Adafruit_GC9A01A::probe->clears;
  clockNow=1100; loop();
  assert(Adafruit_GC9A01A::probe->clears==clears);
  clockNow=2000;
  HardwareSerial::probe->incoming=sentence("GPGGA,120001,0000.000,N,00000.000,E,1,08,1.0,12.0,M,0.0,M,,");
  HardwareSerial::probe->next=0;
  Serial.text.clear(); loop();
  assert(contains(Serial.text,"GPS FIX"));
  assert(contains(Serial.text,"fix=yes"));
  assert(!contains(Serial.text,"0000.000"));
  clockNow=4000; Serial.text.clear(); loop();
  if (!contains(Serial.text,"GPS DATA LOST")) {puts("FAIL: UART silence must distinguish lost GPS data from searching");return 1;}
  assert(contains(Serial.text,"fix=no"));
  puts("PASS: real sketch reads a framed checksum-valid no-fix GPS sentence");
  HardwareSerial::probe->incoming=std::string(500,'?');
  HardwareSerial::probe->next=0;
  clockNow=5000; loop();
  assert(HardwareSerial::probe->next==128);
  assert(contains(Serial.text,"GPS DATA INVALID"));
}
