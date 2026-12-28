#pragma once
#include "Replay.h"
#include <cstdint>
#include <cstring>

namespace bleMailbox {
inline bool control(const uint8_t* data,size_t n,bool saved) {
  if (n==5 && !std::memcmp(data,"tstop",5)) return true;
  if (saved && n==5 && !std::memcmp(data,"pstop",5)) return true;
  if (saved && n==15 && !std::memcmp(data,"pair:",5)) {
    for (size_t i=5;i<n;++i) if (data[i]<'0' || data[i]>'9') return false;
    return true;
  }
  if (saved && ((n==3 && !std::memcmp(data,"won",3)) || (n==4 && !std::memcmp(data,"woff",4)))) return true;
  constexpr const char* controls[]={"sim","ride","pause","resume","stop","gps"};
  for (auto verb:controls) if (n==std::strlen(verb) && !std::memcmp(data,verb,n)) return true;
  return false;
}
inline char pending[160]{};
inline unsigned pendingSize=0;
inline bool processing=false;
inline bool requestError=false;

inline bool enqueue(const uint8_t* data,size_t size) {
  if (!data || !size || size>=sizeof pending || std::memchr(data,0,size) || pendingSize || processing)
    return false;
  std::memcpy(pending,data,size); pending[size]=0; pendingSize=unsigned(size);
  return true;
}

inline void reply(char* out,size_t size,const char* text) {
  if (size) std::snprintf(out,size,"%s",text);
}

inline bool receive(const uint8_t* data,size_t size,char* out,size_t outSize) {
  if (!data || !size || size>=sizeof pending || std::memchr(data,0,size)) {
    reply(out,outSize,"ERR"); return false;
  }
  if (size==1 && data[0]=='?') {
    if (pendingSize || processing) reply(out,outSize,"WAIT");
    else if (requestError) reply(out,outSize,"ERR");
    else replay::uploadQuery(out,outSize,false);
    return true;
  }
  if (pendingSize || processing) {reply(out,outSize,"BUSY"); return true;}
  if (data[0]!='b' && data[0]!='d' && data[0]!='e' && data[0]!='x') {
    reply(out,outSize,"ERR"); return false;
  }
  std::memcpy(pending,data,size); pending[size]=0; pendingSize=unsigned(size);
  reply(out,outSize,"QUEUED"); return true;
}

inline void loop(uint32_t now) {
  replay::uploadTick(now);
  if (!pendingSize) return;
  char line[sizeof pending];
  std::memcpy(line,pending,pendingSize+1);
  pendingSize=0; processing=true;
  requestError=!replay::uploadCommand(line,std::strlen(line),now);
  processing=false;
}
}
