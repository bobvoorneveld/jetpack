#pragma once
#include "Replay.h"
#include <cstdint>
#include <cstring>

namespace bleMailbox {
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
