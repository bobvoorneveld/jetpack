#include "BenchHarness.h"
#include "../Jetpack/Jetpack.ino"

static void sample(bool fixed) {
  const std::string body=fixed ? "GPGGA,120001,0000.000,N,00000.000,E,1,08,1.0,12.0,M,0.0,M,," : "GPGGA,120000,,,,,0,03,99.9,,,,,,";
  unsigned checksum=0;
  for (unsigned char c:body) checksum^=c;
  char suffix[8]; std::snprintf(suffix,sizeof suffix,"*%02X\r\n",checksum);
  HardwareSerial::probe->incoming="$"+body+suffix;
  HardwareSerial::probe->next=0;
  clockNow+=1000;
  Serial.text.clear(); loop();
  assert(contains(Serial.text,fixed ? "fix=yes" : "fix=no"));
}
int main() {
  setup();
  char boot[256]{};
  assert(diagnostics::command("log:0",5,boot,sizeof boot));
  assert(std::strstr(boot,",35,0,") && std::strstr(boot,",36,0,") && std::strstr(boot,",37,0,"));
  assert(contains(Serial.text,"placement=internal"));
  diagnostics::reset();
  diagnostics::record(1,27,0,46,16);
  for (int i=0;i<120;++i) sample(false);
  for (int i=0;i<120;++i) sample(true);
  assert(diagnostics::ring.count==2);
  sample(false);
  assert(diagnostics::ring.count==3);
  for (int i=0;i<120;++i) sample(i%2==0);
  assert(diagnostics::ring.count<=7);
  char out[256]{};
  assert(diagnostics::command("log:0",5,out,sizeof out));
  assert(std::strstr(out,";1,27,0,46,16;"));
}
