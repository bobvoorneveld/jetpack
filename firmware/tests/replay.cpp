#include "BenchHarness.h"
#include "../Jetpack/Jetpack.ino"
#include <iostream>

int main(int argc,char**) {
  setup();
  Serial.input="hello\n"; loop();
  assert(contains(Serial.text,"JP READY"));
  Serial.input="ride\n"; loop();
  assert(contains(Serial.text,"JP ERROR"));
  if (argc==1) return 0;
  std::string line;
  while (std::getline(std::cin,line)) {
    Serial.text.clear(); Serial.input=line+"\n"; loop();
    assert(contains(Serial.text,"JP OK"));
  }
  assert(Panel::strips>=40);
  auto checkLabels=[] {
    for (int y:{34,55,157,190}) {
      int white=0;
      for (auto pixel:Panel::frame[y]) white+=pixel==0xffff;
      assert(white==1 && "Each label must travel with the map, never after it");
    }
  };
  checkLabels();
  auto prints=screenTFT.text.size();
  clockNow+=10000; loop();
  checkLabels();
  assert(screenTFT.text.size()==prints);
  assert(contains(Serial.text,"meters=80"));
  Serial.input="pause\n"; loop(); clockNow+=5000; loop();
  assert(contains(Serial.text,"PAUSE meters=80"));
  Serial.input="resume\n"; loop(); clockNow+=2000000; loop();
  assert(contains(Serial.text,"END meters=10000"));
  Serial.input="reset\nride\n"; loop(); clockNow+=1000; loop();
  assert(contains(Serial.text,"sparks=1 sectors=1"));
  puts("PASS: replay 10 km, pause, end, reset");
}
