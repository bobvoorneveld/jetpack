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
inline bool uploadError;
enum class UploadOwner : uint8_t { none, ble, usb };
inline UploadOwner uploadOwner=UploadOwner::none;
inline uint32_t uploadLast;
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
inline void discardUpload();
inline bool clear() {
  Progress p{};
  if (!store(p,true)) return false;
  // Reset visits, but keep a validated route available for another ride.
  if (loading) discardUpload();
  active=loading=false; uploadOwner=UploadOwner::none;
  knownAtStart=seen=large=index=elapsed=0;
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

inline void discardUpload() {
  loaded=false;
  loading=false;
  received=expected=crc=count=sparks=sectors=0;
  uploadError=false;
}

inline bool uploadBegin(unsigned pointCount,unsigned sparkCount,unsigned sectorCount,uint32_t checksum,
                        uint32_t now) {
  if (loading || uploadOwner==UploadOwner::usb || (active && state!=ended)) return false;
  if (pointCount<2 || pointCount>2200 || !sparkCount || !sectorCount ||
      sparkCount>512 || sectorCount>512 || sparkCount+sectorCount>512) return false;
  active=false;
  discardUpload();
  count=pointCount; sparks=sparkCount; sectors=sectorCount; crc=checksum;
  expected=count*20+(sparks+sectors)*12;
  loading=true; uploadOwner=UploadOwner::ble; uploadLast=now;
  return true;
}

inline bool uploadWrite(unsigned offset,const uint8_t* data,unsigned size,uint32_t now) {
  if (!loading || !data || !size || size>64 || offset!=received || offset>expected || size>expected-offset)
    return false;
  std::memcpy(bytes+offset,data,size);
  received+=size; uploadLast=now;
  return true;
}

inline bool uploadFinish(uint32_t now) {
  if (!loading || uploadError) {
    if (loading) {
      loading=false; uploadOwner=UploadOwner::none; discardUpload(); uploadError=true;
    }
    return false;
  }
  loading=false; uploadOwner=UploadOwner::none; uploadLast=now;
  if (received!=expected || !valid()) {
    discardUpload(); uploadError=true; return false;
  }
  loaded=true; state=ended; active=false; elapsed=index=0; uploadError=false; return true;
}

inline bool uploadAbort() {
  if (!loading && uploadOwner!=UploadOwner::ble) return false;
  discardUpload(); uploadOwner=UploadOwner::none; return true;
}

inline void uploadTick(uint32_t now) {
  if (loading && uint32_t(now-uploadLast)>=30000) {
    discardUpload(); uploadOwner=UploadOwner::none; uploadError=true;
  }
}

inline const char* uploadQuery(char* out,size_t size,bool mailboxBusy=false) {
  if (mailboxBusy) std::snprintf(out,size,"WAIT");
  else if (uploadError) std::snprintf(out,size,"ERR");
  else std::snprintf(out,size,"OK:%u",received);
  return out;
}

inline bool decimal(const char* begin,const char* end,unsigned& value) {
  if (begin==end) return false;
  unsigned result=0;
  for (auto p=begin;p!=end;++p) {
    if (*p<'0' || *p>'9' || result>(UINT32_MAX-unsigned(*p-'0'))/10) return false;
    result=result*10+unsigned(*p-'0');
  }
  value=result; return true;
}

inline bool lowerHex(const char* begin,const char* end,uint32_t& value) {
  if (end-begin!=8) return false;
  uint32_t result=0;
  for (auto p=begin;p!=end;++p) {
    unsigned digit;
    if (*p>='0' && *p<='9') digit=unsigned(*p-'0');
    else if (*p>='a' && *p<='f') digit=unsigned(*p-'a')+10;
    else return false;
    result=(result<<4)|digit;
  }
  value=result; return true;
}

inline const char* find(const char* begin,const char* end,char wanted) {
  for (auto p=begin;p!=end;++p) if (*p==wanted) return p;
  return end;
}

inline bool uploadCommand(const char* line,size_t length,uint32_t now) {
  auto reject=[&]() {
    if (uploadOwner==UploadOwner::usb) return false;
    if (uploadOwner==UploadOwner::ble) {
      discardUpload(); uploadOwner=UploadOwner::none;
    }
    uploadError=true; return false;
  };
  if (!line || !length) return reject();
  if (length==1 && line[0]=='e') return uploadOwner==UploadOwner::usb ? false : uploadFinish(now);
  if (length==1 && line[0]=='x') return uploadOwner==UploadOwner::usb ? false : uploadAbort();
  if (line[0]=='b') {
    if (uploadOwner==UploadOwner::usb) return false;
    const char* p=line+2; const char* end=line+length;
    if (length<3 || line[1]!=':') return reject();
    const char* a=find(p,end,':'); if (a==end) return reject();
    const char* b=find(a+1,end,':'); if (b==end) return reject();
    const char* c=find(b+1,end,':'); if (c==end || find(c+1,end,':')!=end) return reject();
    unsigned points=0,small=0,big=0; uint32_t checksum=0;
    bool ok=decimal(p,a,points) && decimal(a+1,b,small) && decimal(b+1,c,big) && lowerHex(c+1,end,checksum);
    if (!ok || !uploadBegin(points,small,big,checksum,now)) return reject();
    return true;
  }
  if (line[0]=='d') {
    if (uploadOwner==UploadOwner::usb) return false;
    if (length<5 || line[1]!=':') return reject();
    const char* colon=find(line+2,line+length,':');
    if (colon==line+length || colon==line+2 || colon+1==line+length) return reject();
    unsigned offset=0;
    if (!decimal(line+2,colon,offset) || (length-1-(colon-line))%2 || (length-1-(colon-line))/2>64) return reject();
    uint8_t decoded[64]{}; unsigned countBytes=(length-1-(colon-line))/2;
    for (unsigned i=0;i<countBytes;++i) {
      char hi=colon[1+i*2],lo=colon[2+i*2];
      auto digit=[](char c)->int {return c>='0'&&c<='9'?c-'0':c>='a'&&c<='f'?c-'a'+10:-1;};
      int a=digit(hi),b=digit(lo);
      if (a<0 || b<0) return reject();
      decoded[i]=uint8_t(a*16+b);
    }
    if (!uploadWrite(offset,decoded,countBytes,now)) return reject();
    return true;
  }
  return reject();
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
    if (loading || uploadOwner!=UploadOwner::none || (active && state!=ended)) return reply(false);
    unsigned pointCount=0, sparkCount=0, sectorCount=0, checksum=0;
    char extra;
    if (std::sscanf(line,"load %4u %3u %3u %8x%c",&pointCount,&sparkCount,&sectorCount,&checksum,&extra)!=4 ||
        pointCount<2 || pointCount>2200 || !sparkCount || !sectorCount || sparkCount>512 || sectorCount>512 ||
        sparkCount+sectorCount>512) return reply(false);
    active=false; loaded=false; received=0; uploadError=false;
    count=pointCount; sparks=sparkCount; sectors=sectorCount; crc=checksum;
    expected=count*20+(sparks+sectors)*12;
    loading=true; uploadOwner=UploadOwner::usb; uploadLast=now; return reply(true);
  }
  if (*line==':') {
    size_t n=std::strlen(++line);
    if (uploadOwner!=UploadOwner::usb || !loading || !n || n%2 || n>192 || n/2>expected-received) return reply(false);
    const char* digits="0123456789abcdef";
    for (unsigned i=0;i<n;i+=2) {
      auto a=std::strchr(digits,line[i]),b=std::strchr(digits,line[i+1]);
      if (!a || !b) {loading=false; uploadOwner=UploadOwner::none; uploadError=true; return reply(false);}
      bytes[received++]=uint8_t((a-digits)*16+(b-digits));
    }
    uploadLast=now;
    return reply(true);
  }
  if (is("finish")) {
    if (uploadOwner!=UploadOwner::usb || !loading) return reply(false);
    loading=false; uploadOwner=UploadOwner::none; uploadLast=now; loaded=received==expected && valid();
    if (!loaded) uploadError=true;
    return reply(loaded);
  }
  if (is("ride")) {
    if (loading || uploadOwner!=UploadOwner::none) return reply(false);
    Progress p{};
    if (!loaded || !store(p,false)) return reply(false);
    if (p.id!=crc) p={};
    if (p.small>sparks || p.big>sectors) return reply(false);
    knownAtStart=seen=p.small; large=p.big; elapsed=index=0; last=now;
    state=running; active=dirty=true; advance(now); return reply(state!=failed);
  }
  if (is("gps")) {
    if (loading || uploadOwner!=UploadOwner::none) return reply(false);
    active=false; reply(true); return false;
  }
  if (is("sim")) {
    if (loading || uploadOwner!=UploadOwner::none) return reply(false);
    active=false; return false;
  }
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
  if (state==failed) return "ERROR";
  if (state==ended) return "END";
  if (state==paused) return "PAUSE";
  return point(index+1).gap()?"GAP":"RUN";
}
inline void report() {
  float speed; auto p=current(speed); char text[112];
  std::snprintf(text,sizeof text,"RIDE %s meters=%u sparks=%u sectors=%u kmh=%.1f\n",status(),unsigned((p.mm()+500)/1000),seen,large,double(speed));
  Serial.print(text);
}
}
