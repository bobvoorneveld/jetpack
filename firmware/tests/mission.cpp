#include "BenchHarness.h"
#include "../Jetpack/Jetpack.ino"
void step(const char* input,const char* expected) {
  Serial.input=input; Serial.text.clear(); clockNow+=1000; loop();
  if (!contains(Serial.text,expected)) {puts(expected); std::exit(1);}
  assert(contains(Serial.text,"fix=no"));
}
int main() {
  setup(); step("sim\n","SIM RUN points=1 meters=0");
  assert(screenTFT.text[screenTFT.text.size()-3]=="SIM RUN");
  step("","SIM RUN points=2 meters=5");
  step("pause\r\n","SIM PAUSE points=2 meters=5");
  step("","SIM PAUSE points=2 meters=5");
  step("resume\n","SIM RUN points=3 meters=5");
  assert(bench.trail==1);
  step("","SIM RUN points=4 meters=10");
  assert(bench.trail==17);
  step("stop\n","SIM END points=4 meters=10");
  step("gps\n","NO GPS DATA"); assert(!contains(Serial.text,"SIM"));
  step("flash\n","layout=BLOCKED");
  step("invalidoversizedsim\n","NO GPS DATA"); assert(!contains(Serial.text,"SIM"));
  step("sim\n","SIM RUN points=1 meters=0");
  for (int i=0;i<239;++i) step("","SIM RUN");
  step("","SIM RUN points=241 meters=1200");
  assert(bench.trail==(1ULL<<48)-1);
  step("stop\n","SIM END points=241 meters=1200");
  step("","SIM END points=241 meters=1200");
  step("sim\n","SIM RUN points=1 meters=0");
  assert(!bench.trail);
  puts("PASS: continuous ride, pause gap, manual stop, restart and GPS return");
}
