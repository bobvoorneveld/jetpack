#include "BenchHarness.h"
#include "../Jetpack/Jetpack.ino"
#include "../Jetpack/BleMailbox.h"
#include <iostream>

static void checkCourse() {
  const replay::Point path[]={{0,0,0,0,100},{1000,1,0,100000,100},
    {2000,1,-1,200000,100},{3000,1,-1,200000,100},
    {9000,9,9,0x80000000u|200000,100},{10000,8,9,300000,100}};
  std::memcpy(replay::bytes,path,sizeof path);
  replay::count=6;
  auto check=[](unsigned i,unsigned ms,float x,float y) {
    replay::index=i; replay::elapsed=ms;
    float angle=replay::course();
    assert(fabsf(sinf(angle)-x)<.001f && fabsf(-cosf(angle)-y)<.001f);
    replay::state=i+1==replay::count?replay::ended:replay::running;
    replay::dirty=true;
    replay::draw(screenTFT,ms);
    // Sample inside each wing, not on the antialiased diagonal.
    assert(Panel::frame[124][112]==0x47da && Panel::frame[124][128]==0xffff);
    assert(Panel::frame[120][120]==0x0907);
    bool flying=i==0 || i==1 || i==4;
    assert((Panel::frame[130][120]==0xffe0)==flying);
    assert((Panel::frame[136][120]==0xfd00)==flying);
    if (ms==0) {
      // Eastbound: the straight boundary sits 38 pixels above the rider.
      for (int row=81;row<=83;++row) assert(Panel::frame[row][120]==0x21ea);
      assert(Panel::frame[84][120]==0x0884);
    }
    // Eastbound: north is left. Northbound: north is up.
    int nx=lroundf(-112*x),ny=lroundf(112*y);
    assert(Panel::frame[120+ny][120+nx]==0xf800);
    assert(Panel::frame[117-ny][120-nx]==0xffff); // Z
    assert(Panel::frame[117+nx][120-ny]==0xffff); // O
    assert(Panel::frame[120-nx][118+ny]==0xffff); // W
    assert(Panel::frame[120+lroundf(79.196f*(y-x))][120-lroundf(79.196f*(x+y))]==0x9cf3);
    assert(Panel::frame[86][190]!=0xf800);
    assert(Panel::frame[0][0]==0 && Panel::frame[120][238]!=0);
    for (int j=1;j<16;++j) if (j%4) {
      float a=j*.3926990817f-angle;
      assert(Panel::frame[120-lroundf(112*cosf(a))][120+lroundf(112*sinf(a))]==0x9cf3);
    }
    if (ms==1000) {
      // The diagonal frame should contain blended grid edges away from labels.
      bool blended=false;
      for (int row=80;row<98;++row) for (int col=70;col<170;++col) {
        auto p=Panel::frame[row][col];
        if (p>0x0884 && p<0x21ea) blended=true;
      }
      assert(blended);
    }
  };
  check(0,0,1,0); check(1,1000,.7071f,-.7071f);
  check(2,2500,0,-1); check(3,7000,0,-1);
  check(4,9000,-1,0); check(5,10000,-1,0);
  replay::index=replay::elapsed=replay::count=0;
  replay::state=replay::running; replay::painted=Panel::strips=0;
}

int main(int argc,char**) {
  checkCourse();
  setup();
  Serial.input="load 2 1 1 00000000\n"; loop();
  assert(!replay::loading && !contains(Serial.text,"JP OK"));
  Serial.input="ride\n"; loop();
  assert(contains(Serial.text,"JP ERROR"));
  if (argc==1) return 0;
  std::string line;
  while (std::getline(std::cin,line)) {
    if (line.rfind("upload ",0)==0) {
      char reply[32]{};
      auto request=line.substr(7);
      assert(bleMailbox::receive(reinterpret_cast<const uint8_t*>(request.data()),request.size(),reply,sizeof reply));
      assert(!std::strcmp(reply,"QUEUED"));
      bleMailbox::loop(clockNow++);
      assert(bleMailbox::receive(reinterpret_cast<const uint8_t*>("?"),1,reply,sizeof reply));
      assert(!std::strncmp(reply,"OK:",3));
    } else if (line.rfind("control ",0)==0) {
      auto control=line.substr(8);
      assert(bench.remote(control.data(),control.size(),clockNow));
      loop();
    } else assert(false && "Unknown integration command");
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
  auto has=[](uint16_t color) {
    for (auto& row:Panel::frame) for (auto pixel:row) if (pixel==color) return true;
    return false;
  };
  constexpr uint16_t fresh=0x046e,known=0x2a2c,again=0x6a52;
  assert(has(fresh) && !has(known) && !has(again));
  auto prints=screenTFT.text.size();
  clockNow+=10000; loop();
  checkLabels();
  assert(screenTFT.text.size()==prints);
  assert(contains(Serial.text,"meters=1000"));
  // The fixture travels east. Its trail should extend down, not left.
  assert(Panel::frame[145][120]==0x07ff && Panel::frame[120][95]!=0x07ff);
  assert(bench.remote("pause",5,clockNow)); loop(); clockNow+=5000; loop();
  assert(Panel::frame[130][120]==0x07ff);
  assert(contains(Serial.text,"PAUSE meters=1000"));
  assert(bench.remote("resume",6,clockNow)); loop(); clockNow+=2000000; loop();
  assert(contains(Serial.text,"END meters=10000"));
  assert(has(fresh) && !has(again));
  assert(bench.remote("ride",4,clockNow)); loop();
  assert(has(again) && has(known) && !has(fresh));
  assert(!bench.remote("reset",5,clockNow));
  Serial.input="reset\nride\n"; loop(); clockNow+=1000; loop();
  assert(has(fresh) && !has(known) && !has(again));
  assert(contains(Serial.text,"sparks=2 sectors=1"));
  puts("PASS: BLE replay 10 km, pause, end, reset");
}
