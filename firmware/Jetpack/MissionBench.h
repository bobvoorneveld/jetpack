#pragma once
#include "Replay.h"
#include "UsbLogs.h"
#include <cstdint>
#include <cstdio>
#include <cstring>
#ifdef ARDUINO
#include <esp_flash.h>
#include <esp_partition.h>
#include <nvs.h>
#endif

template<class Partition> inline const char* flashLayout(uint32_t physical,uint32_t configured,
    const Partition* ota,const Partition* first,const Partition* second,const Partition* store,bool fat) {
  if (physical<configured || configured<0x400000 || !ota || ota->address!=0xe000 || ota->size!=0x2000 ||
      !first || first->address!=0x10000 || !second || !store) return "BLOCKED";
  if (fat && configured==0x1000000 && first->size==0x300000 && second->address==0x310000 &&
      second->size==0x300000 && store->address==0x610000 && store->size==0x9e0000) return "FAT16M";
  if (!fat && first->size==0x140000 && second->address==0x150000 && second->size==0x140000 &&
      store->address==0x290000 && store->size==0x160000) return "DEFAULT";
  return "BLOCKED";
}

inline void reportFlash() {
  // Compare the physical chip with the layout selected at build time.
  // Partition sizes are capacities, not free space. This probe writes nothing.
  uint32_t physical=0, configured=0, a=0, b=0, data=0;
  const char* layout="BLOCKED";
#ifdef ARDUINO
  auto* chip=esp_flash_default_chip;
  auto* first=esp_partition_find_first(ESP_PARTITION_TYPE_APP,ESP_PARTITION_SUBTYPE_APP_OTA_0,nullptr);
  auto* second=esp_partition_find_first(ESP_PARTITION_TYPE_APP,ESP_PARTITION_SUBTYPE_APP_OTA_1,nullptr);
  auto* store=esp_partition_find_first(ESP_PARTITION_TYPE_DATA,ESP_PARTITION_SUBTYPE_DATA_SPIFFS,"spiffs");
  const bool fat=!store;
  if (fat) store=esp_partition_find_first(ESP_PARTITION_TYPE_DATA,ESP_PARTITION_SUBTYPE_DATA_FAT,"ffat");
  auto* ota=esp_partition_find_first(ESP_PARTITION_TYPE_DATA,ESP_PARTITION_SUBTYPE_DATA_OTA,nullptr);
  if (first) a=first->size;
  if (second) b=second->size;
  if (store) data=store->size;
  if (chip && esp_flash_get_physical_size(chip,&physical)==ESP_OK && esp_flash_get_size(chip,&configured)==ESP_OK)
    layout=flashLayout(physical,configured,ota,first,second,store,fat);
#endif
  char text[160];
  std::snprintf(text,sizeof text,"FLASH physical=%lu configured=%lu ota0=%lu ota1=%lu data=%lu layout=%s\n",
    (unsigned long)physical,(unsigned long)configured,(unsigned long)a,(unsigned long)b,(unsigned long)data,
    layout);
  Serial.print(text);
}

// Only the built-in loop uses these bits: one per cell, shared across laps.
// NVS is the ESP32's persistent key-value store. Replay has a separate key
// space, so a lap cannot reveal cells on an uploaded route.
struct Visits {
  uint8_t bits[32]{};
  bool has(unsigned i) const {return bits[i/8] & (1u<<(i%8));}
  unsigned count() const {
    unsigned n=0;
    for (auto b:bits) n+=__builtin_popcount(b);
    return n;
  }
  bool transfer(bool write) {
#ifdef ARDUINO
    nvs_handle_t handle;
    if (nvs_open("jp_sim_v1",NVS_READWRITE,&handle)!=ESP_OK) return false;
    size_t size=sizeof bits;
    bool ok;
    if (write) ok=nvs_set_blob(handle,"visits",bits,size)==ESP_OK && nvs_commit(handle)==ESP_OK;
    else {
      auto result=nvs_get_blob(handle,"visits",bits,&size);
      ok=result==ESP_ERR_NVS_NOT_FOUND || (result==ESP_OK && size==sizeof bits);
    }
    nvs_close(handle);
    return ok;
#else
    static uint8_t saved[32]{};
    if (write) std::memcpy(saved,bits,sizeof bits);
    else std::memcpy(bits,saved,sizeof bits);
    return true;
#endif
  }
  bool mark(unsigned i) {
    // Avoid a flash write on revisits. Publish a new bit to the display
    // only after the updated copy has been saved successfully.
    if (has(i)) return true;
    Visits next=*this;
    next.bits[i/8]|=1u<<(i%8);
    if (!next.transfer(true)) return false;
    *this=next;
    return true;
  }
};

struct MissionBench {
  Visits visits;
  enum Mode { live, running, paused, ended } mode=live;
  uint32_t last=0;
  unsigned position=0, points=0, meters=0, previous=0;
  bool linked=false;
  uint64_t trail=0; // One bit per five-metre segment of the synthetic loop.
  bool interpolate=false;
  char line[208]{};
  unsigned length=0;
  const char* status() const {
    return mode==running ? "SIM RUN" : mode==paused ? "SIM PAUSE" : "SIM END";
  }
  // Only dispatch on the main loop, never inside a radio callback. Do not
  // interrupt an upload or grant remote access to storage/reset commands.
  bool remote(const char* data,size_t n,uint32_t now) {
    if (length || replay::loading || !data) return false;
    constexpr const char* allowed[]={"sim","ride","pause","resume","stop","gps"};
    for (auto verb:allowed) {
      if (n!=std::strlen(verb) || std::memcmp(data,verb,n)) continue;
      if (!std::strcmp(verb,"ride") && !replay::loaded) return false;
      std::strcpy(line,verb);
      command(now);
      return true;
    }
    return false;
  }
  void command(uint32_t now) {
    if (replay::uploadOwner==replay::UploadOwner::ble) return;
    // reset clears both sets of bench visits, not the entire device. The
    // two writes are separate: a failure can leave only the first cleared.
    if (!std::strcmp(line,"reset")) {
      Visits empty;
      if (!empty.transfer(true) || !replay::clear()) {Serial.print("RESET FAILED\n"); return;}
      *this=MissionBench{};
      Serial.print("RESET SIM hexes=0\n");
      return;
    }
    if (replay::command(line,now)) {
      // Here live means the synthetic loop is idle. An active replay still
      // takes precedence over the GPS view in showStatus().
      if (replay::active || replay::loading) mode=live;
      return;
    }
    if (!std::strcmp(line,"flash")) reportFlash();
    if (!std::strcmp(line,"gps")) mode=live;
    if (!std::strcmp(line,"sim") && (mode==live || mode==ended)) {
      Visits saved;
      if (!saved.transfer(false)) {Serial.print("SIM STORAGE ERROR\n"); return;}
      visits=saved;
      mode=running; previous=position=points=meters=0; linked=interpolate=false; trail=0; last=now-1000;
    }
    if (!std::strcmp(line,"pause") && mode==running) {mode=paused; linked=interpolate=false;}
    if (!std::strcmp(line,"resume") && mode==paused) mode=running;
    if (!std::strcmp(line,"stop") && mode!=live) mode=ended;
  }
  void tick(uint32_t now) {
    replay::uploadTick(now);
    replay::advance(now);
    for (int n=0;n<224 && Serial.available()>0;++n) {
      int c=Serial.read();
      if (c=='\n' || c=='\r') {
        if (length && length<sizeof line) {
          line[length]=0;
#ifdef JETPACK_USB_LOGS_ENABLED
          if (!std::strcmp(line,"logs")) {
            usbLogs::request(now);
            length=0;
            continue;
          }
#endif
          command(now);
        }
        length=0;
      } else if (c>=32 && c<=126 && length<sizeof line) line[length++]=char(c);
      else length=sizeof line;
    }
    if ((mode!=running && mode!=paused) || uint32_t(now-last)<1000) return;
    last=now;
    if (mode==running) {
      unsigned cell=(position/40)%6;
      // Each leg joins two cell centers. At the shared edge, both count.
      if ((position%40<=20 && !visits.mark(cell)) ||
          (position%40>=20 && !visits.mark((cell+1)%6))) {
        mode=ended; Serial.print("SIM STORAGE ERROR\n"); return;
      }
      interpolate=linked;
      if (linked) {
        trail|=1ULL<<((previous/5)%48);
        meters+=position-previous;
      }
      previous=position; linked=true; ++points;
    }
    // In sim the rider keeps moving during a recording pause. Clearing
    // linked on pause prevents the next point from drawing or counting the
    // missing stretch. In contrast, pause in Replay freezes the route clock.
    position+=5;
  }
};
