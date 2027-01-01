// Jetpack | First Mission — ESP32S3 Dev Module, USB-to-UART programming port.
// Start with setup() for wiring, then follow one pass through loop():
//   GPS receiver -> GpsInput -> live diagnostics, even during playback.
//   Serial or BLE controls -> MissionBench -> built-in loop or BLE replay.
//   showStatus() -> one of those views owns the round display at a time.
// Neither map needs a GPS fix. GPS SEARCH describes the receiver, not the ride.
#include "MissionBench.h"
#include "GpsInput.h"
#include "SimMap.h"
#include "ReplayMap.h"
#include "Diagnostics.h"
#include <cstdio>
#include <cstring>
#ifdef ARDUINO
#include <SPI.h>
#include <Adafruit_GC9A01A.h>
#endif
HardwareSerial gpsPort(1);
GpsInput gpsInput;
MissionBench bench;

// Keep all signals on the 3V3 side of the board.
constexpr int lcdDC=9, lcdCS=10, lcdSDA=11, lcdSCL=12, lcdRST=13;
Adafruit_GC9A01A screenTFT(&SPI, lcdDC, lcdCS, lcdRST);
constexpr uint16_t spaceColor=0x0083, iceColor=0x3F7F;

void drawSplash();
#ifdef JETPACK_BLE_DEBUG
#include "DebugBLE.h"
#endif
void showStatus(uint32_t now) {
  // Cache what is on the panel, not the state of the ride. Replay overwrites
  // the entire panel, so invalidate the cached view before returning from it.
  static const char* previous=nullptr;
  static char counts[24]{}, signal[24]{};
  char label[24], strength[24];
  static auto displayed=MissionBench::live;
  static unsigned location=0;
  static unsigned phase=0;
  static uint64_t drawnTrail=0;
#ifdef JETPACK_BLE_DEBUG
  if (debugBLE::tick(now)) { displayed=MissionBench::ended; phase=99; return; }
#endif
  if (replay::active) {
    displayed=MissionBench::ended; phase=99;
    replay::draw(screenTFT,now); return;
  }
  if (bench.mode!=MissionBench::live) {
    // Interpolate only a known, uninterrupted segment; never extrapolate a fix.
    unsigned frame=bench.mode==MissionBench::running && bench.interpolate
      ? uint32_t(now-bench.last)/250 : 3;
    if (displayed==bench.mode && location==bench.previous && phase==frame && drawnTrail==bench.trail) return;
    displayed=bench.mode; location=bench.previous; phase=frame; drawnTrail=bench.trail;
    simmap::Scene scene(frame==3 ? location : location-5,frame==3 ? 0.f : (frame+1)*1.25f,bench.visits);
    std::snprintf(label,sizeof label,"%ld m",lroundf(scene.range*40));
#ifdef ARDUINO
    // A one-bit stencil marks only the letters. SimMap leaves the moving
    // hexes visible between digits instead of painting a box behind the range.
    static GFXcanvas1 mask(120,160);
    if (mask.getBuffer()) {
      mask.fillScreen(0);
      mask.setTextColor(1);
      mask.setTextSize(2);
      mask.setCursor(60-6*int(std::strlen(bench.status())),4);
      mask.print(bench.status());
      mask.setTextSize(3);
      mask.setCursor(60-9*int(std::strlen(label)),123);
      mask.print(label);
      mask.setTextSize(1);
      mask.setCursor(39,152);
      mask.print("NO SYNC");
      simmap::draw(screenTFT,scene,iceColor,bench.trail,mask.getBuffer(),bench.mode==MissionBench::running);
      return;
    }
#endif
    simmap::draw(screenTFT,scene,iceColor,bench.trail,nullptr,bench.mode==MissionBench::running);
    screenTFT.setTextColor(iceColor);
    screenTFT.setTextSize(2);
    screenTFT.setCursor(120-6*int(std::strlen(bench.status())),44);
    screenTFT.print(bench.status());
    screenTFT.setTextColor(0xFFFF);
    screenTFT.setTextSize(3);
    screenTFT.setCursor(120-9*int(std::strlen(label)),163);
    screenTFT.print(label);
    screenTFT.setTextSize(1);
    screenTFT.setCursor(99,192);
    screenTFT.print("NO SYNC");
    return;
  }
  if (displayed!=MissionBench::live) {
    displayed=MissionBench::live; previous=nullptr; drawSplash();
  }
  const char* status=gpsInput.status(now);
  std::snprintf(label,sizeof label,"USED:%s VIEW:%s",gpsInput.used(now),gpsInput.sky.view);
  std::snprintf(strength,sizeof strength,"PEAK %s dBHz",gpsInput.sky.peak);
  if (previous && !std::strcmp(previous,status) && !std::strcmp(counts,label) && !std::strcmp(signal,strength)) return;
  previous=status;
  std::strcpy(counts,label);
  std::strcpy(signal,strength);
  screenTFT.fillRect(20,117,200,21,spaceColor);
  screenTFT.fillRect(30,140,180,18,spaceColor);
  screenTFT.fillRect(48,161,144,18,spaceColor);
  screenTFT.setTextSize(2);
  screenTFT.setTextColor(iceColor);
  screenTFT.setCursor((240-static_cast<int>(std::strlen(status))*12)/2,122);
  screenTFT.print(status);
  screenTFT.setCursor((240-static_cast<int>(std::strlen(label))*12)/2,141);
  screenTFT.print(label);
  screenTFT.setCursor((240-static_cast<int>(std::strlen(strength))*12)/2,162);
  screenTFT.print(strength);
}

static void benchEvent(uint8_t id,int32_t detail) {
#ifdef ARDUINO
  const auto caps=MALLOC_CAP_INTERNAL|MALLOC_CAP_8BIT;
  diagnostics::record(millis()/1000,id,detail,heap_caps_get_free_size(caps)/1024,
                      heap_caps_get_largest_free_block(caps)/1024);
#else
  diagnostics::record(millis()/1000,id,detail,0,0);
#endif
}

void setup() {
  rgbLedWrite(48, 0, 0, 0);
  Serial.begin(115200);
  simmap::begin();
  benchEvent(1,0);
  benchEvent(35,simmap::psramTotal()/1024);
  benchEvent(36,simmap::psramFree()/1024);
  benchEvent(37,simmap::ready() ? int(simmap::placement()==simmap::Placement::psram) : -1);
  Serial.print("Jetpack v0.5.17 First Mission | USB 115200 | GPS RX GPIO4 9600 | RGB off\n");
  char memoryReport[112]{};
  simmap::startupReport(memoryReport,sizeof memoryReport);
  Serial.print(memoryReport);
  reportFlash();
#ifdef ARDUINO
  gpsPort.setRxBufferSize(1024); // Buffer incoming sentences during SPI transfers.
#endif
  gpsPort.begin(9600, SERIAL_8N1, 4, -1);
  // The display labels its SPI clock and data pins SCL and SDA. We only
  // send pixels, so SPI needs no return data pin (MISO).
  SPI.begin(lcdSCL, -1, lcdSDA, lcdCS);
  screenTFT.begin(16000000); // Faster SPI transfer, not faster route playback.
  drawSplash();
#ifdef JETPACK_BLE_DEBUG
  pinMode(0,INPUT_PULLUP);
#endif
  showStatus(millis());
}

void drawSplash() {
  screenTFT.fillScreen(spaceColor);
  screenTFT.fillTriangle(120,32,90,82,120,70,0xFFFF);
  screenTFT.fillTriangle(120,32,150,82,120,70,iceColor);
  screenTFT.setTextSize(2);
  screenTFT.setTextColor(0xFFFF);
  screenTFT.setCursor(78,92);
  screenTFT.print("JETPACK");
  screenTFT.setTextSize(2);
  screenTFT.setTextColor(iceColor);
  screenTFT.setCursor(84,186);
  screenTFT.print("v0.5.17");
}

// Animate only the perimeter, without clearing the logo.
void orbit(unsigned long now) {
  static int last = -1;
  const int step = (now % 3000) / 125;
  if (last == step) return;
  last = step;
  const int offset[] = {0,28,55,78,95,106,110,106,95,78,55,28,0,-28,-55,-78,-95,-106,-110,-106,-95,-78,-55,-28};
  for (int i=0; i<24; ++i) {
    const int age = (step + 24 - i) % 24;
    screenTFT.fillCircle(120 + offset[i], 120 - offset[(i+6)%24], 3,
                         age == 0 ? 0xFFFF : age < 5 ? iceColor : 0x11C8);
  }
}

void loop() {
  static uint32_t lastReport = 0;
  const uint32_t now = millis();
  // Bound work per iteration so a noisy UART cannot starve the display.
  for (unsigned remaining=128; remaining && gpsPort.available()>0; --remaining) {
    const int value=gpsPort.read();
    if (value<0) break;
    gpsInput.ingest(static_cast<char>(value),now);
  }
  gpsInput.sky.expire(now);
#ifdef JETPACK_BLE_DEBUG
  if (debugBLE::restartPending()) {
    showStatus(now);
    if (debugBLE::restartReady(now)) ESP.restart();
    delay(20);
    return;
  }
#endif
  bench.tick(now);
  showStatus(now);
  if (bench.mode==MissionBench::live && !replay::active) orbit(now);
  if (uint32_t(now - lastReport) >= 1000) {
    // The USB heartbeat is independent of map redraws. Report receiver health
    // and playback separately without printing coordinates or raw sentences.
    lastReport = now;
    const gps::Fix fix=gpsInput.fix(now);
    // Keep the USB heartbeat, but coalesce flapping fixes in the BLE history.
    static bool loggedFix=false;
    static uint32_t lastFixEvent=0;
    static bool gpsWasFixed=false;
    if (fix.valid!=gpsWasFixed && (!loggedFix || uint32_t(now-lastFixEvent)>=30000)) {
      loggedFix=true;
      lastFixEvent=now;
      gpsWasFixed=fix.valid;
      benchEvent(fix.valid?7:8,0);
    }
    static bool gpxWasActive=false;
    if (replay::active!=gpxWasActive) {
      gpxWasActive=replay::active;
      benchEvent(replay::active?9:10,0);
    }
    char report[208];
    std::snprintf(report,sizeof report,
      "GPS status=%s bytes=%lu accepted=%lu ignored=%lu errors=%lu satellites=%s view=%s peak_dBHz=%s fix=%s\n",
      gpsInput.status(now),static_cast<unsigned long>(gpsInput.bytes),
      static_cast<unsigned long>(gpsInput.accepted),static_cast<unsigned long>(gpsInput.ignored),
      static_cast<unsigned long>(gpsInput.errors),
      gpsInput.used(now),gpsInput.sky.view,gpsInput.sky.peak,fix.valid ? "yes" : "no");
    Serial.print(report);
    if (replay::active) replay::report();
    if (bench.mode!=MissionBench::live) {
      std::snprintf(report,sizeof report,"%s points=%u meters=%u\n",bench.status(),bench.points,bench.meters);
      Serial.print(report);
    }
  }
#ifdef JETPACK_USB_LOGS_ENABLED
  usbLogs::pump(now);
#endif
  delay(20);
}
