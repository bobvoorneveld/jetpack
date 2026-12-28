#include "BenchHarness.h"
#include "../Jetpack/Jetpack.ino"

int main() {
  setup();
  const replay::Point path[]={{0,0,0,0,100},{30000,1,0,100000,100}};
  std::memcpy(replay::bytes,path,sizeof path);
  replay::count=2;
  replay::state=replay::running;
  replay::active=replay::dirty=true;
  replay::last=clockNow;
  loop();
  for(int i=0;i<20;++i) {
    assert(Serial.text.find("PERF")==std::string::npos);
    clockNow+=250; loop();
  }
  assert(Serial.text.find("PERF fps=4.00 avg_ms=60.00 max_ms=60.00 compute_ms=0.00 display_ms=60.00 missed=0 heap=12345")!=std::string::npos);
  Serial.text.clear();
  clockNow+=5000; loop();
  assert(Serial.text.find("missed=19")!=std::string::npos);
  Serial.text.clear();
  Serial.input="pause\n"; loop();
  clockNow+=6000; loop();
  Serial.input="resume\n"; loop();
  clockNow+=250; loop();
  assert(replay::elapsed==10250);
  assert(Serial.text.find("PERF")==std::string::npos);
}
