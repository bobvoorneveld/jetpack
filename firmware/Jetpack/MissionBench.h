#pragma once
#include <cstdint>
#include <cstdio>
#include <cstring>
#ifdef ARDUINO
#include <esp_flash.h>
#include <esp_partition.h>
#endif

inline void reportFlash() {
  uint32_t physical=0, configured=0, a=0, b=0, data=0;
  bool known=false;
#ifdef ARDUINO
  auto* chip=esp_flash_default_chip;
  auto* first=esp_partition_find_first(ESP_PARTITION_TYPE_APP,ESP_PARTITION_SUBTYPE_APP_OTA_0,nullptr);
  auto* second=esp_partition_find_first(ESP_PARTITION_TYPE_APP,ESP_PARTITION_SUBTYPE_APP_OTA_1,nullptr);
  auto* store=esp_partition_find_first(ESP_PARTITION_TYPE_DATA,ESP_PARTITION_SUBTYPE_DATA_SPIFFS,"spiffs");
  auto* ota=esp_partition_find_first(ESP_PARTITION_TYPE_DATA,ESP_PARTITION_SUBTYPE_DATA_OTA,nullptr);
  if (first) a=first->size;
  if (second) b=second->size;
  if (store) data=store->size;
  known=chip && esp_flash_get_physical_size(chip,&physical)==ESP_OK &&
    esp_flash_get_size(chip,&configured)==ESP_OK && physical>=configured && configured>=0x400000 &&
    ota && ota->address==0xe000 && ota->size==0x2000 &&
    first && first->address==0x10000 && a==0x140000 &&
    second && second->address==0x150000 && b==0x140000 &&
    store && store->address==0x290000 && data==0x160000;
#endif
  char text[160];
  std::snprintf(text,sizeof text,"FLASH physical=%lu configured=%lu ota0=%lu ota1=%lu data=%lu layout=%s\n",
    (unsigned long)physical,(unsigned long)configured,(unsigned long)a,(unsigned long)b,(unsigned long)data,
    known ? "DEFAULT" : "BLOCKED");
  Serial.print(text);
}

// A virtual rider moves five metres per tick, including while paused.
struct MissionBench {
  enum Mode { live, running, paused, ended } mode=live;
  uint32_t last=0;
  unsigned position=0, points=0, meters=0, previous=0;
  bool linked=false;
  uint64_t trail=0; // One bit per five-metre segment of the synthetic loop.
  bool interpolate=false;
  char line[10]{};
  unsigned length=0;
  const char* status() const {
    return mode==running ? "SIM RUN" : mode==paused ? "SIM PAUSE" : "SIM END";
  }
  void command(uint32_t now) {
    if (!std::strcmp(line,"flash")) reportFlash();
    if (!std::strcmp(line,"gps")) mode=live;
    if (!std::strcmp(line,"sim") && (mode==live || mode==ended)) {
      mode=running; previous=position=points=meters=0; linked=interpolate=false; trail=0; last=now-1000;
    }
    if (!std::strcmp(line,"pause") && mode==running) {mode=paused; linked=interpolate=false;}
    if (!std::strcmp(line,"resume") && mode==paused) mode=running;
    if (!std::strcmp(line,"stop") && mode!=live) mode=ended;
  }
  void tick(uint32_t now) {
    for (int n=0;n<32 && Serial.available()>0;++n) {
      int c=Serial.read();
      if (c=='\n' || c=='\r') {
        if (length && length<sizeof line) {line[length]=0; command(now);}
        length=0;
      } else if (c>=32 && c<=126 && length<sizeof line) line[length++]=char(c);
      else length=sizeof line;
    }
    if ((mode!=running && mode!=paused) || uint32_t(now-last)<1000) return;
    last=now;
    if (mode==running) {
      interpolate=linked;
      if (linked) {
        trail|=1ULL<<((previous/5)%48);
        meters+=position-previous;
      }
      previous=position; linked=true; ++points;
    }
    position+=5;
  }
};
