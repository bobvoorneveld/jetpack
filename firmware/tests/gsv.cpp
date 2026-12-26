#include "BenchHarness.h"
#include "../Jetpack/Jetpack.ino"

std::string nmea(const std::string& body) {
  unsigned checksum=0;
  for (unsigned char c:body) checksum^=c;
  char suffix[8];
  std::snprintf(suffix,sizeof suffix,"*%02X\r\n",checksum);
  return "$"+body+suffix;
}
void tick(std::string input, unsigned step=1000) {
  Serial.text.clear();
  clockNow+=step;
  auto& uart=*HardwareSerial::probe;
  uart.incoming=input;
  uart.next=0;
  loop();
  assert(!uart.available());
}
int main() {
  setup();
  const auto other=nmea("GPVTG,,T,,M,,N,,K,N");
  auto damaged=other;
  damaged[8]='X';
  tick(other+damaged+nmea("GPGGA,broken"));
  if (!contains(Serial.text,"accepted=0 ignored=1 errors=2")) {
    puts("FAIL: separate valid unsupported sentences from bad checksums and malformed GPS data"); return 1;
  }
  assert(!contains(Serial.text,"rejected="));
  puts("PASS: diagnostic counters");
  tick(nmea("GPGSV,1,1,02,01,45,123,33,06,10,090,"));
  if (!contains(Serial.text,"view=2 peak_dBHz=33")) {puts("FAIL: missing sky view before fix");return 1;}
  assert(contains(Serial.text,"GPS SEARCH") && contains(Serial.text,"fix=no"));
  const auto first=nmea("GPGSV,2,1,05,01,45,123,41,02,10,090,,03,11,220,15,04,22,042,12");
  const auto last=nmea("GPGSV,2,2,05,05,12,120,21");
  tick(first); assert(contains(Serial.text,"view=2 peak_dBHz=33"));
  tick(last); assert(contains(Serial.text,"view=5 peak_dBHz=41"));
  tick(last+nmea("GPGSV,1,1,01,01,99,042,31"));
  assert(contains(Serial.text,"errors=4"));
  tick(nmea("GPGSV,1,1,00")); assert(contains(Serial.text,"view=0 peak_dBHz=--"));
  tick("",5100); assert(contains(Serial.text,"view=-- peak_dBHz=--"));
  puts("PASS: complete GSV cycles, invalid fields and expiry");
  tick(nmea("GPGGA,120000,,,,,0,03,99.9,,,,,,")+nmea("GPRMC,120000,V,,,,,,,010100,,,N"));
  Adafruit_GC9A01A::probe->text.clear();
  tick(nmea("GPGSV,1,1,04,01,45,123,33,06,10,090,,07,,,20,08,,,25"));
  bool counts=false, peak=false;
  for (auto& s:Adafruit_GC9A01A::probe->text) {
    counts|=s=="USED:3 VIEW:4"; peak|=s=="PEAK 33 dBHz";
  }
  if (!counts || !peak || !contains(Serial.text,"satellites=3 view=4")) {puts("FAIL: show independent GGA and GSV data despite void RMC");return 1;}
  tick(nmea("GPGSV,1,1,01,03,,,"));
  assert(contains(Serial.text,"satellites=-- view=1 peak_dBHz=--"));
  puts("PASS: TFT and serial diagnostics before fix");
}
