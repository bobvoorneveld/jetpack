#include "../Jetpack/GpsInput.h"
#include <cassert>
#include <cstdio>
#include <cstring>
#include <string>
std::string frame(const std::string& body) {
  unsigned checksum=0; for (unsigned char c:body) checksum^=c;
  char suffix[8]; std::snprintf(suffix,sizeof suffix,"*%02X\r\n",checksum);
  return "$"+body+suffix;
}
void send(GpsInput& input,const std::string& text,std::uint32_t now) {for(char c:text) input.ingest(c,now);}
int main() {
  const auto searching=frame("GPGGA,120000,,,,,0,03,99.9,,,,,,");
  const auto fixed=frame("GPGGA,120001,0000.000,N,00000.000,E,1,08,1.0,12.0,M,0.0,M,,");
  GpsInput stale;
  send(stale,fixed.substr(0,fixed.size()-1),100);
  assert(stale.accepted==0 && !stale.fix(100).valid);
  send(stale,"\n",11100);
  if(stale.fix(11100).valid || !std::strcmp(stale.status(11100),"GPS FIX")) {
    puts("FAIL: a newline after 11 seconds must not restore a stale GPS fix"); return 1;
  }
  GpsInput threshold;
  send(threshold,fixed.substr(0,fixed.size()-1),100);
  send(threshold,"\n",2099);
  assert(threshold.accepted==1 && threshold.fix(2099).valid);
  send(threshold,fixed.substr(0,fixed.size()-1),3000);
  send(threshold,"\n",5000);
  assert(threshold.accepted==1 && !threshold.fix(5000).valid);
  GpsInput silenceWrap;
  const std::uint32_t silenceStart=UINT32_MAX-1000;
  send(silenceWrap,fixed.substr(0,fixed.size()-1),silenceStart);
  send(silenceWrap,"\n",silenceStart+2000);
  assert(silenceWrap.accepted==0 && !silenceWrap.fix(silenceStart+2000).valid);
  send(silenceWrap,searching,silenceStart+2001);
  assert(silenceWrap.accepted==1 && !std::strcmp(silenceWrap.status(silenceStart+2001),"GPS SEARCH"));
  GpsInput input;
  send(input,"$"+std::string(100,'X')+searching,100);
  if(input.accepted!=0) {puts("FAIL: an overflowed frame must be discarded through its newline");return 1;}
  assert(input.errors==1);
  send(input,searching,200);
  assert(input.accepted==1 && !std::strcmp(input.status(200),"GPS SEARCH"));
  auto corrupted=searching;
  corrupted.insert(10,1,'\r');
  send(input,corrupted,300);
  if(input.accepted!=1) {puts("FAIL: an embedded control byte must not be silently removed");return 1;}
  GpsInput fragmented;
  const auto half=searching.size()/2;
  send(fragmented,searching.substr(0,half),500);
  assert(fragmented.accepted==0 && !fragmented.fix(500).valid);
  send(fragmented,searching.substr(half),501);
  assert(fragmented.accepted==1);
  auto badChecksum=searching;
  badChecksum[badChecksum.find('*')+1]='Z';
  send(fragmented,badChecksum,600);
  assert(fragmented.accepted==1 && fragmented.errors==1);
  assert(!std::strcmp(fragmented.status(2501),"GPS DATA INVALID"));
  assert(!std::strcmp(fragmented.status(2600),"GPS DATA LOST"));
  GpsInput rollover;
  rollover.bytes=UINT32_MAX; rollover.accepted=UINT32_MAX;
  const std::uint32_t nearWrap=UINT32_MAX-500;
  send(rollover,searching,nearWrap);
  assert(rollover.accepted==0);
  assert(!std::strcmp(rollover.status(nearWrap+1999),"GPS SEARCH"));
  assert(!std::strcmp(rollover.status(nearWrap+2000),"GPS DATA LOST"));
  puts("PASS: overflow discard and next-frame recovery");
}
