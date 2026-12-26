#pragma once
#include <cmath>
#include <cstring>
#include <cstdio>
#include <cstdint>
#ifdef ARDUINO
#include <nvs.h>
#endif

namespace replay {
// The Mac player converts GPX into three consecutive little-endian arrays:
// timed points, then Sparks and Sectors ordered by first contact per layer.
// The device reads from this RAM buffer instead of parsing XML during a ride.
// ms is time from the start. x and y use Spark center spacing as one unit;
// scale converts that unit to local ground meters. The high bit of flags
// breaks the incoming segment; the remaining bits hold cumulative millimeters.
struct Point {
  uint32_t ms;
  float x,y;
  uint32_t flags;
  float scale;
  bool gap() const {return flags>>31;}
  uint32_t mm() const {return flags&0x7fffffffu;}
};
struct Cell {uint32_t ms; int32_t q,r;};
static_assert(sizeof(Point)==20 && sizeof(Cell)==12);
inline uint8_t bytes[2200*20+512*12];
inline unsigned count,sparks,sectors,received,expected,crc;
inline bool loaded,loading,active,dirty;
inline uint32_t elapsed,last,painted;
inline unsigned index,seen,large;
// Freeze the saved Spark prefix before the first sample of every ride.
inline unsigned knownAtStart;
enum State {running,paused,ended,failed};
inline State state;
inline Point point(unsigned i) {Point p; std::memcpy(&p,bytes+i*20,20); return p;}
inline Cell cell(unsigned i) {Cell c; std::memcpy(&c,bytes+count*20+i*12,12); return c;}

// One replay slot. Prefix counts address the sorted first-touch lists.
// For example, small=3 means the first three Spark entries are already known.
// Flash holds the payload checksum and both counts, not the route or clock.
// After power loss, reload the same route to recover those discoveries.
struct Progress {uint32_t id,small,big;};
inline bool store(Progress& p,bool write) {
#ifdef ARDUINO
  nvs_handle_t h;
  if (nvs_open("jp_replay",NVS_READWRITE,&h)!=ESP_OK) return false;
  size_t size=sizeof p;
  bool ok;
  if (write) ok=nvs_set_blob(h,"progress",&p,size)==ESP_OK && nvs_commit(h)==ESP_OK;
  else {
    auto result=nvs_get_blob(h,"progress",&p,&size);
    ok=result==ESP_ERR_NVS_NOT_FOUND || (result==ESP_OK && size==sizeof p);
  }
  nvs_close(h);
  return ok;
#else
  static Progress saved{};
  if (write) saved=p; else p=saved;
  return true;
#endif
}
inline bool clear() {
  Progress p{};
  if (!store(p,true)) return false;
  active=loading=false; knownAtStart=seen=large=index=elapsed=0;
  return true;
}
inline bool valid() {
  uint32_t sum=~0u;
  for (unsigned i=0;i<received;++i) {
    sum^=bytes[i];
    for (int j=0;j<8;++j) sum=(sum>>1)^((sum&1)?0xedb88320u:0u);
  }
  if (~sum!=crc) return false;
  Point prev{};
  for (unsigned i=0;i<count;++i) {
    auto p=point(i);
    if (!(fabsf(p.x)<=500 && fabsf(p.y)<=500 && p.scale>=1 && p.scale<=400) ||
        p.ms>86400000 || p.mm()<prev.mm() || p.mm()>10000000) return false;
    if (!i && (p.ms || p.mm())) return false;
    if (i && (p.ms<=prev.ms || (p.gap()? p.mm()!=prev.mm() :
        p.ms-prev.ms>5000 || fabsf(p.x-prev.x)>2.01f || fabsf(p.y-prev.y)>2.01f))) return false;
    prev=p;
  }
  for (unsigned i=0;i<sparks+sectors;++i) {
    auto c=cell(i);
    if (c.ms>prev.ms || c.q< -1024 || c.q>1024 || c.r< -1024 || c.r>1024) return false;
    if ((i==0 || i==sparks)? c.ms!=0 : c.ms<cell(i-1).ms) return false;
  }
  return prev.mm()==10000000;
}
inline void advance(uint32_t now) {
  // Follow elapsed time rather than frame count. A slow display update can
  // cross several samples, so consume every due point and first contact.
  if (!active || state!=running) return;
  auto end=point(count-1).ms;
  elapsed+=uint32_t(now-last)>=end-elapsed ? end-elapsed : uint32_t(now-last);
  last=now;
  while (index+1<count && point(index+1).ms<=elapsed) ++index;
  unsigned a=seen,b=large;
  while (a<sparks && cell(a).ms<=elapsed) ++a;
  while (b<sectors && cell(sparks+b).ms<=elapsed) ++b;
  if (a!=seen || b!=large) {
    // Only discoveries change persistent progress. Replaying from the start
    // moves the rider back but never retracts visits for the same payload.
    Progress p{crc,a,b};
    if (!store(p,true)) {state=failed; dirty=true; Serial.print("JP ERROR\n"); return;}
    seen=a; large=b;
  }
  if (elapsed==end) {state=ended; dirty=true;}
}
inline bool reply(bool ok) {Serial.print(ok?"JP OK\n":"JP ERROR\n"); return true;}
inline bool command(const char* line,uint32_t now) {
  // USB sequence: hello -> load (sizes and checksum) -> :hex chunks ->
  // finish (validate) -> ride. The return value means "command consumed",
  // not success: JP OK / JP ERROR tell the sender whether to continue.
  auto is=[&](const char* s){return !std::strcmp(line,s);};
  if (is("hello")) {Serial.print("JP READY\n"); return true;}
  if (!std::strncmp(line,"load ",5)) {
    active=loaded=loading=false; received=0;
    char extra;
    if (std::sscanf(line,"load %4u %3u %3u %8x%c",&count,&sparks,&sectors,&crc,&extra)!=4 ||
        count<2 || count>2200 || !sparks || !sectors || sparks>512 || sectors>512 || sparks+sectors>512) return reply(false);
    expected=count*20+(sparks+sectors)*12;
    loading=true; return reply(true);
  }
  if (*line==':') {
    size_t n=std::strlen(++line);
    if (!loading || !n || n%2 || n>192 || n/2>expected-received) return reply(false);
    const char* digits="0123456789abcdef";
    for (unsigned i=0;i<n;i+=2) {
      auto a=std::strchr(digits,line[i]),b=std::strchr(digits,line[i+1]);
      if (!a || !b) {loading=false; return reply(false);}
      bytes[received++]=uint8_t((a-digits)*16+(b-digits));
    }
    return reply(true);
  }
  if (is("finish")) {
    if (!loading) return reply(false);
    loading=false; loaded=received==expected && valid(); return reply(loaded);
  }
  if (is("ride")) {
    Progress p{};
    if (!loaded || !store(p,false)) return reply(false);
    if (p.id!=crc) p={};
    if (p.small>sparks || p.big>sectors) return reply(false);
    knownAtStart=seen=p.small; large=p.big; elapsed=index=0; last=now;
    state=running; active=dirty=true; advance(now); return reply(state!=failed);
  }
  if (is("gps")) {active=loading=false; reply(true); return false;}
  if (is("sim")) {active=loading=false; return false;}
  if (!active) return false;
  if (is("pause") && state==running) state=paused;
  else if (is("resume") && state==paused) {state=running; last=now;}
  else if (is("stop")) state=ended;
  else return false;
  dirty=true; return reply(true);
}
inline Point current(float& speed) {
  Point a=point(index);
  speed=0;
  if (index+1<count) {
    Point b=point(index+1);
    if (!b.gap()) {
      // Interpolate only inside a recorded segment. Across a gap, hold the
      // last point with zero speed until the next sample becomes current.
      // Millimeters per millisecond equal meters per second; display km/h.
      float f=float(elapsed-a.ms)/(b.ms-a.ms);
      if (state==running) speed=3.6f*(b.mm()-a.mm())/(b.ms-a.ms);
      a.x+=f*(b.x-a.x); a.y+=f*(b.y-a.y);
      a.flags=a.mm()+uint32_t(f*(b.mm()-a.mm()));
    }
  }
  return a;
}
inline const char* status() {
  return state==failed?"ERROR":state==ended?"END":state==paused?"PAUSE":point(index+1).gap()?"GAP":"RUN";
}
inline void report() {
  float speed; auto p=current(speed); char text[112];
  std::snprintf(text,sizeof text,"RIDE %s meters=%u sparks=%u sectors=%u kmh=%.1f\n",status(),unsigned((p.mm()+500)/1000),seen,large,double(speed));
  Serial.print(text);
}
}
