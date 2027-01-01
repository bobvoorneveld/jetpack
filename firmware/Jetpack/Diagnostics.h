#pragma once

#include <cstdarg>
#include <cstdint>
#include <cstdio>
#include <cstring>
#ifdef ESP_PLATFORM
#include <freertos/FreeRTOS.h>
#include <freertos/portmacro.h>
#endif

namespace diagnostics {

struct __attribute__((packed)) Event {
  uint16_t seconds;
  uint8_t id;
  int32_t detail;
  uint8_t freeKiB;
  uint8_t largestKiB;
};

struct Ring {
  Event events[100]{};
  uint32_t next=1;
  uint8_t head=0;
  uint8_t count=0;
};

static_assert(sizeof(Ring)<=1024,"diagnostic ring exceeds 1024 bytes");

struct Snapshot {
  bool cleared=false;
  bool valid=false;
  uint32_t first=0;
  uint32_t end=0;
  uint32_t count=0;
  Event events[5]{};
};

inline Ring ring;
#ifdef ESP_PLATFORM
inline portMUX_TYPE mutex=portMUX_INITIALIZER_UNLOCKED;
inline void lock() { portENTER_CRITICAL(&mutex); }
inline void unlock() { portEXIT_CRITICAL(&mutex); }
#else
inline void lock() {}
inline void unlock() {}
#endif

inline bool trustedSessionEstablished(bool savedTrust,bool securityEstablished,
                                      bool contacted) {
  return savedTrust && securityEstablished && contacted;
}

inline uint8_t saturated(uint32_t value) {
  return static_cast<uint8_t>(value>255 ? 255 : value);
}

inline void record(uint32_t seconds,uint8_t id,int32_t detail,uint32_t freeBytes,
                   uint32_t largestBytes) {
  lock();
  Event& event=ring.events[ring.head];
  event.seconds=static_cast<uint16_t>(seconds);
  event.id=id;
  event.detail=detail;
  event.freeKiB=saturated(freeBytes);
  event.largestKiB=saturated(largestBytes);
  ring.head=static_cast<uint8_t>((ring.head+1)%100);
  if (ring.count<100) ++ring.count;
  ++ring.next;
  unlock();
}

inline void reset() {
  lock();
  ring.head=0;
  ring.count=0;
  if (ring.next!=1) ++ring.next;
  unlock();
}

inline bool decimal(const char* text,size_t size,uint32_t& value) {
  if (!size) return false;
  uint32_t result=0;
  for (size_t i=0;i<size;++i) {
    if (text[i]<'0' || text[i]>'9') return false;
    const uint32_t digit=static_cast<uint32_t>(text[i]-'0');
    if (result>(UINT32_MAX-digit)/10) return false;
    result=result*10+digit;
  }
  value=result;
  return true;
}

inline bool append(char*& out,size_t& left,const char* format,...) {
  va_list args;
  va_start(args,format);
  const int written=std::vsnprintf(out,left,format,args);
  va_end(args);
  if (written<0 || static_cast<size_t>(written)>=left) return false;
  out+=written;
  left-=static_cast<size_t>(written);
  return true;
}

inline bool capture(const char* input,size_t size,Snapshot& snapshot) {
  snapshot=Snapshot{};
  if (!input) return false;
  if (size==8 && !std::memcmp(input,"logclear",8)) {
    lock();
    ring.head=0;
    ring.count=0;
    if (ring.next!=1) ++ring.next;
    unlock();
    snapshot.cleared=true;
    snapshot.valid=true;
    return true;
  }
  if (size<4 || std::memcmp(input,"log:",4)) {
    return false;
  }
  uint32_t cursor=0;
  if (!decimal(input+4,size-4,cursor)) {
    return false;
  }

  uint32_t first=0,end=0,count=0;
  bool valid=false;
  lock();
  end=ring.next;
  const uint32_t oldest=end-ring.count;
  first=cursor==0 ? oldest : cursor;
  valid=cursor==0 || (cursor>=oldest && cursor<=end);
  count=valid && end>first ? (end-first>5 ? 5 : end-first) : 0;
  if (valid) {
    for (uint32_t i=0;i<count;++i) {
      const uint32_t sequence=first+i;
      const uint32_t offset=sequence-oldest;
      const uint8_t index=static_cast<uint8_t>((ring.head+100-ring.count+offset)%100);
      snapshot.events[i]=ring.events[index];
    }
  }
  unlock();
  snapshot.first=first;
  snapshot.end=end;
  snapshot.count=count;
  snapshot.valid=valid;
  return valid;
}

inline bool format(const Snapshot& snapshot,char* output,size_t capacity) {
  if (!output || !capacity || !snapshot.valid) return false;
  output[0]=0;
  if (snapshot.cleared)
    return std::snprintf(output,capacity,"CLEARED")<static_cast<int>(capacity);
  char* out=output;
  size_t left=capacity;
  bool ok=append(out,left,"D1:%u:%u:%u",snapshot.first,snapshot.first+snapshot.count,snapshot.end);
  for (uint32_t i=0;ok && i<snapshot.count;++i) {
    const Event event=snapshot.events[i];
    ok=append(out,left,";%u,%u,%ld,%u,%u",unsigned(event.seconds),unsigned(event.id),
              static_cast<long>(event.detail),unsigned(event.freeKiB),unsigned(event.largestKiB));
  }
  if (!ok) std::snprintf(output,capacity,"ERR");
  return ok;
}

inline bool command(const char* input,size_t size,char* output,size_t capacity) {
  if (!output || !capacity) return false;
  Snapshot snapshot{};
  if (!capture(input,size,snapshot)) {
    std::snprintf(output,capacity,"ERR");
    return false;
  }
  if (!format(snapshot,output,capacity)) {
    std::snprintf(output,capacity,"ERR");
    return false;
  }
  return true;
}

}
