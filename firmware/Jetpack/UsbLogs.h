#pragma once

// Only the bench UART bridge, never native USB CDC or production.
#if defined(JETPACK_USB_LOGS) && JETPACK_USB_LOGS == 1 && !defined(JETPACK_PRODUCTION) && \
    (!defined(ARDUINO) || (defined(JETPACK_BLE_DEBUG) && defined(ARDUINO_USB_CDC_ON_BOOT) && !ARDUINO_USB_CDC_ON_BOOT))
#define JETPACK_USB_LOGS_ENABLED 1
#include "Diagnostics.h"

namespace usbLogs {
// Main loop only. Pin the sequence range, not the ring or a copy of it.
struct Reader {
  bool active=false, started=false;
  uint32_t first=0, count=0, sent=0, requested=0;
};
inline Reader reader;

inline void request(uint32_t now) {
  if (reader.active) return;
  diagnostics::lock();
  const auto& ring=diagnostics::ring;
  reader={true,false,ring.next-ring.count,ring.count,0,now};
  diagnostics::unlock();
}

// Only numeric domains used by the corresponding producers. New events
// require explicit review before exposing their details on an untrusted port.
inline int32_t detail(uint8_t id,int32_t value) {
  switch (id) {
    case 19: case 20: return value>=-1 && value<=65535 ? value : 0;
    case 22: case 24: return value>=-32768 && value<=16384 ? value : 0;
    case 23: case 25: case 26: return value>=100 && value<=599 ? value : 0;
    case 27: return ((value>=1 && value<=8) || (value>=913600 && value<=1086400)) ? value : 0;
    case 34: return value>=0 && value<=0x1ffff ? value : 0;
    case 35: case 36: return value>=0 && value<=16384 ? value : 0;
    case 37: return value>=-1 && value<=1 ? value : 0;
    default: return 0;
  }
}

inline void pump(uint32_t now) {
  auto& r=reader;
  if (!r.active) return;
  if (uint32_t(now-r.requested)>=10000) { r.active=false; return; }
  const int room=Serial.availableForWrite();
  if (room<=0) return;
  char line[48];
  int n;
  bool done=false;
  if (!r.started) n=std::snprintf(line,sizeof line,"LOGS BEGIN %u\n",unsigned(r.count));
  else if (r.sent==r.count) {
    n=std::snprintf(line,sizeof line,"LOGS END %u\n",unsigned(r.sent));
    done=true;
  } else {
    diagnostics::Event event{};
    diagnostics::lock();
    const auto& ring=diagnostics::ring;
    const uint32_t age=ring.next-(r.first+r.sent);
    const bool valid=age && age<=ring.count;
    if (valid) event=ring.events[(ring.head+100-age)%100];
    diagnostics::unlock();
    if (!valid) {
      n=std::snprintf(line,sizeof line,"LOGS ABORT\n");
      done=true;
    } else {
      n=std::snprintf(line,sizeof line,"LOGS %u %u %ld %u %u\n",unsigned(event.seconds),
        event.id<=37 ? unsigned(event.id) : 0u,long(detail(event.id,event.detail)),
        unsigned(event.freeKiB),unsigned(event.largestKiB));
    }
  }
  if (n<=0 || size_t(n)>=sizeof line) { r.active=false; return; }
  if (room<n) return;
  // One complete line per pass after normal work; never flush or wait for space.
  if (Serial.write(reinterpret_cast<const uint8_t*>(line),size_t(n))!=size_t(n) || done)
    r.active=false;
  else if (!r.started) r.started=true;
  else ++r.sent;
}
}
#endif
