#include "BenchHarness.h"
#include "../Jetpack/Jetpack.ino"

void tick(const char* line="") {
  Serial.input=line; clockNow+=1000; loop();
}
int main() {
  assert(sizeof simmap::map==28800 && "two indexed pixels per byte");
  for (unsigned i=0;i<240*240;++i) simmap::paint(i,i%16);
  for (unsigned i=0;i<240*240;++i) assert(simmap::ink(i)==i%16);
  setup(); tick("sim\n");
  assert(Panel::strips && "missing map");
  auto* simStrip=Panel::lastStrip;
  assert(screenTFT.text[screenTFT.text.size()-2]=="20 m");
  assert(screenTFT.text.back()=="NO SYNC");
  uint16_t start[240][240];
  std::memcpy(start,Panel::frame,sizeof start);
  bool changedDirection=false;
  for (int i=0;i<48;++i) {
    int arrow=0,grid=0,visited=0;
    for (int y=0;y<240;++y) for (int x=0;x<240;++x) {
      int radius2=(x-120)*(x-120)+(y-120)*(y-120);
      auto color=Panel::frame[y][x];
      if (radius2>119*119) assert(!color);
      if (radius2>=99*99 && color==iceColor) {
        ++arrow;
        if (start[y][x]!=color) changedDirection=true;
      }
      assert(color!=0x0002 || y<100);
      grid+=color==0x21EA; visited+=color==0x136D;
    }
    assert(arrow>50 && grid>500 && visited>500);
    tick();
    if (!i) assert(std::memcmp(start,Panel::frame,sizeof start)!=0);
  }
  assert(changedDirection);
  for (int i=0;i<6;++i) tick();
  assert(Panel::frame[145][120]==0x07FF && "missing trail behind rider");
  assert(Panel::frame[136][120]==0xfd00);
  auto last=Panel::strips;
  clockNow+=250; loop();
  assert(Panel::strips>last && "missing intermediate map frame");
  assert(bench.points==55 && bench.meters==270);
  tick("stop\n"); tick("sim\n");
  assert(std::memcmp(start,Panel::frame,sizeof start)!=0 && "previous lap must persist");
  tick("reset\n");
  assert(bench.mode==MissionBench::live && !bench.points && !bench.meters && !bench.trail);
  assert(contains(Serial.text,"RESET SIM hexes=0"));
  tick("sim\n");
  assert(!std::memcmp(start,Panel::frame,sizeof start));
  tick("pause\n"); auto frozen=Panel::strips; tick(); assert(frozen==Panel::strips);
  assert(Panel::frame[136][120]!=0xfd00);
  tick("resume\n"); assert(Panel::strips>frozen);
  screenTFT.text.clear(); tick("gps\n");
  assert(screenTFT.text.at(0)=="JETPACK" && screenTFT.text.at(2)=="NO GPS DATA");
  uint8_t mask[120*160/8]{};
  mask[123*15]=0x80;
  mask[sizeof mask-1]=1;
  for (int i=0;i<192;++i) {
    simmap::Scene scene((i/4)*5,(i%4)*1.25f,bench.visits);
    simmap::draw(screenTFT,scene,iceColor,(1ULL<<48)-1,mask,true);
    assert(Panel::frame[163][60]==0xFFFF && Panel::frame[199][179]==0xFFFF);
    assert(Panel::frame[163][61]!=0xFFFF && Panel::frame[163][61]!=0x0002);
  }
  replay::Point p{0,0,0,0,100};
  std::memcpy(replay::bytes,&p,sizeof p);
  replay::count=1; replay::state=replay::ended; replay::dirty=true;
  Panel::lastStrip=nullptr;
  replay::draw(screenTFT,clockNow);
  assert(simStrip && Panel::lastStrip==simStrip && "reuse one SPI strip");
  puts("PASS: clipped, moving round map, rim guidance, lap, pause and live restoration");
}
