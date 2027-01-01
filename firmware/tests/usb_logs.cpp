#define JETPACK_USB_LOGS 1
#include "BenchHarness.h"
#include "../Jetpack/Jetpack.ino"

static void steps(int count) {
  while (count--) {
    const auto before=Serial.writes;
    loop();
    assert(Serial.writes-before<=1);
  }
}
static std::string readLogs() {
  Serial.text.clear(); Serial.input="logs\r\n"; steps(105);
  return Serial.text;
}
int main() {
  setup(); loop(); diagnostics::reset(); Serial.text.clear();
  assert(!bench.remote("logs",4,clockNow));
  Serial.input="logclear\nlog:0\nLOGS\nlogs x\nlo\x01gs\n"+std::string(300,'x')+"logs\nlo";
  steps(4); assert(Serial.text.empty());
  Serial.input="gs\r\n"; steps(3);
  assert(Serial.text=="LOGS BEGIN 0\nLOGS END 0\n");
  for (int i=0;i<100;++i) diagnostics::record(i,23,200+i,300,42);
  for (int first:{0,1}) {
    if (first) diagnostics::record(100,23,300,300,42);
    const auto before=diagnostics::ring;
    std::string expected="LOGS BEGIN 100\n";
    for (int i=first;i<first+100;++i)
      expected+="LOGS "+std::to_string(i)+" 23 "+std::to_string(200+i)+" 255 42\n";
    expected+="LOGS END 100\n";
    assert(readLogs()==expected && readLogs()==expected);
    assert(!std::memcmp(&before,&diagnostics::ring,sizeof before));
  }
  Serial.text.clear(); Serial.input="logs\nlogs\n"; steps(1);
  diagnostics::record(101,1,0,0,0); steps(3);
  assert(Serial.text=="LOGS BEGIN 100\nLOGS ABORT\n");
  diagnostics::reset();
  for (int id:{1,23,42}) diagnostics::record(1,id,123456789,8,2);
  diagnostics::record(2,38,61,7,3);
  assert(readLogs()=="LOGS BEGIN 4\nLOGS 1 1 0 8 2\nLOGS 1 23 0 8 2\nLOGS 1 0 0 8 2\n"
                     "LOGS 2 0 0 7 3\nLOGS END 4\n");
  diagnostics::reset(); diagnostics::record(5,37,-1,22,10);
  assert(bench.remote("sim",3,clockNow));
  Serial.text.clear(); Serial.room=0; Serial.input="logs\n"; steps(2);
  Serial.room=2; steps(2); assert(Serial.text.empty());
  Serial.room=64; steps(1); diagnostics::record(6,1,0,0,0); steps(4);
  assert(Serial.text=="LOGS BEGIN 1\nLOGS 5 37 -1 22 10\nLOGS END 1\n");
  assert(bench.mode==MissionBench::running);
  const auto points=bench.points;
  Serial.room=0; Serial.input="logs\n"; steps(1); clockNow+=11000; steps(1);
  Serial.text.clear(); Serial.room=64; steps(5); assert(Serial.text.empty());
  assert(bench.points>points && bench.remote("pause",5,clockNow));
  Serial.input="logs\n"; steps(1); diagnostics::reset(); steps(2);
  assert(Serial.text=="LOGS BEGIN 2\nLOGS ABORT\n");
  puts("PASS USB logs: parser, snapshot, privacy, pressure and simulation");
}
