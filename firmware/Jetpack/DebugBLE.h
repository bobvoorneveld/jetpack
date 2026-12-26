#pragma once
// We call IDF directly, bypassing WiFiProv's startup hook. Tell Arduino 4.x
// before setup() to retain controller memory for the later BOOT button press.
#include <esp32-hal-alloc-ble-mem.h>
#include <esp_wifi.h>
#include <esp_heap_caps.h>
#include "RadioBuffers.h"
#include "PairQR.h"
#include "BleMailbox.h"
#include <esp_event.h>
#include <esp_netif.h>
#include <network_provisioning/manager.h>
#include <network_provisioning/scheme_ble.h>
#include <esp_srp.h>
#include <esp_random.h>
#if CORE_DEBUG_LEVEL > 0
#error Disable core logging before provisioning
#endif
namespace debugBLE {
// One physically requested session per boot. Espressif owns the authenticated
// transport; only a bounded mailbox crosses from its BLE task to loop().
inline portMUX_TYPE mux=portMUX_INITIALIZER_UNLOCKED;
inline char pending[16]{},snapshot[320]="WAIT";
inline bool contacted=false,active=false,attempted=false,configured=false;
inline bool cachedLoading=false,cachedUploadSession=false,cachedUploadError=false,cachedUsbSession=false;
inline bool cachedActive=false,cachedCanBegin=true;
inline unsigned cachedReceived=0;
inline uint32_t started;
inline esp_err_t request(uint32_t,const uint8_t* data,ssize_t n,uint8_t** out,ssize_t* size,void*) {
  if (!data || n<1 || n>=160 || memchr(data,0,n)) return ESP_ERR_INVALID_ARG;
  auto reply=static_cast<char*>(malloc(sizeof snapshot));
  if (!reply) return ESP_ERR_NO_MEM;
  portENTER_CRITICAL(&mux);
  if (n==6 && !memcmp(data,"status",6)) {
    contacted=true;
    strcpy(reply,snapshot);
  } else if (n==1 && data[0]=='?') {
    if (!contacted) strcpy(reply,"BUSY");
    else if (bleMailbox::pendingSize || bleMailbox::processing) strcpy(reply,"WAIT");
    else if (bleMailbox::requestError || cachedUploadError) strcpy(reply,"ERR");
    else snprintf(reply,sizeof snapshot,"OK:%u",cachedReceived);
  } else if (contacted && ((data[0]=='b') || (data[0]=='d') || (data[0]=='e') || (data[0]=='x'))) {
    const bool blocked=bleMailbox::pendingSize || bleMailbox::processing || pending[0] ||
      (data[0]=='b' && (!cachedCanBegin || cachedLoading || cachedUploadSession || cachedUsbSession)) ||
      (data[0]!='b' && cachedUsbSession) ||
      (data[0]=='x' && !cachedUploadSession && !cachedLoading);
    if (blocked) strcpy(reply,"BUSY");
    else if (!bleMailbox::enqueue(data,size_t(n))) strcpy(reply,"BUSY");
    else strcpy(reply,"QUEUED");
  } else if (contacted && !pending[0] && !bleMailbox::pendingSize && !bleMailbox::processing &&
             !cachedLoading && !cachedUsbSession) {
    constexpr const char* controls[]={"sim","ride","pause","resume","stop","gps"};
    bool allowed=false;
    for (auto control:controls) if (size_t(n)==strlen(control) && !memcmp(data,control,n)) allowed=true;
    if (!allowed) strcpy(reply,"ERR");
    else {
      memcpy(pending,data,n); pending[n]=0;
      strcpy(reply,"QUEUED");
    }
  } else if (contacted) {
    strcpy(reply,"BUSY");
  } else {
    strcpy(reply,"BUSY");
  }
  portEXIT_CRITICAL(&mux);
  *out=reinterpret_cast<uint8_t*>(reply); *size=strlen(reply);
  return ESP_OK;
}
inline esp_netif_t* station=nullptr;
inline bool connected() {
  esp_netif_ip_info_t info{};
  return station && esp_netif_is_netif_up(station) && esp_netif_get_ip_info(station,&info)==ESP_OK && info.ip.addr;
}
inline void reportMemory(const char* stage) {
  constexpr uint32_t caps=MALLOC_CAP_INTERNAL|MALLOC_CAP_8BIT;
  Serial.printf("BLE MEM %s free=%u largest=%u min=%u\n",stage,
    unsigned(heap_caps_get_free_size(caps)),unsigned(heap_caps_get_largest_free_block(caps)),
    unsigned(heap_caps_get_minimum_free_size(caps)));
}
inline bool start(char* code,char* name) {
  reportMemory("before-wifi");
  // Use the same IDF network stack as the provisioning manager. The Arduino
  // WiFi wrapper plus the renderer exceeds the default application partition.
  if (esp_netif_init()!=ESP_OK) return false;
  auto events=esp_event_loop_create_default();
  if (events!=ESP_OK && events!=ESP_ERR_INVALID_STATE) return false;
  station=esp_netif_create_default_wifi_sta();
  wifi_init_config_t wifi=WIFI_INIT_CONFIG_DEFAULT();
  prepareBuffers(wifi);
  if (!station || esp_wifi_init(&wifi)!=ESP_OK || esp_wifi_set_mode(WIFI_MODE_STA)!=ESP_OK ||
      esp_wifi_start()!=ESP_OK) return false;
  network_prov_mgr_config_t config{};
  config.scheme=network_prov_scheme_ble;
  config.mode=NETWORK_PROV_MODE_SESSION_ONLY;
  if (network_prov_mgr_init(config)!=ESP_OK) return false;
  // Already configured: keep the saved network, expose only local controls.
  static network_prov_security2_params_t params{};
  char *salt=nullptr,*verifier=nullptr;
  int length=0;
  for(int i=0;i<12;++i) code[i]="ABCDEFGHJKLMNPQRSTUVWXYZ23456789"[esp_random()&31];
  snprintf(name,16,"PROV_JP%04X",unsigned(esp_random()&65535));
  bool ok=network_prov_mgr_is_wifi_provisioned(&configured)==ESP_OK &&
    (configured || network_prov_mgr_enable_provisioning()==ESP_OK) &&
    esp_srp_gen_salt_verifier("wifiprov",8,code,12,&salt,16,&verifier,&length)==ESP_OK;
  if(ok) {
    reportMemory("before-ble");
    params={salt,16,verifier,uint16_t(length)};
    ok=network_prov_mgr_endpoint_create("jp-debug")==ESP_OK &&
       network_prov_mgr_start_provisioning(NETWORK_PROV_SECURITY_2,&params,name,nullptr)==ESP_OK &&
       network_prov_mgr_endpoint_register("jp-debug",request,nullptr)==ESP_OK;
    reportMemory(ok?"ready":"failed");
  }
  if (!ok) {network_prov_mgr_deinit(); free(salt); free(verifier); return false;}
  if (configured) esp_wifi_connect();
  return true;
}
inline bool tick(uint32_t now) {
  static bool released=false,waiting=false;
  static const char* result="-";
  if (!attempted) {
    if (digitalRead(0)) { released=true; return false; }
    if (!released || replay::active || replay::loading || bench.mode!=MissionBench::live) return false;
    attempted=true;
    char proof[13]{},name[16]{};
    if (!start(proof,name)) {Serial.print("BLE START FAILED\n"); return false;}
    active=waiting=true; started=millis();
    screenTFT.fillScreen(spaceColor); screenTFT.setTextSize(1); screenTFT.setTextColor(iceColor);
    screenTFT.setCursor(87,22); screenTFT.print(name);
    screenTFT.setCursor(84,210); screenTFT.print(proof);
    screenTFT.setTextSize(2);
    drawPairQR(name,proof);
    reportMemory("after-qr");
    return true;
  }
  if (!active) return false;
  if (uint32_t(now-started)>=900000) {
    active=false; network_prov_mgr_deinit(); return false;
  }
  replay::uploadTick(now);
  portENTER_CRITICAL(&mux);
  cachedLoading=replay::loading;
  cachedUploadSession=replay::uploadOwner==replay::UploadOwner::ble;
  cachedUploadError=replay::uploadError;
  cachedUsbSession=replay::uploadOwner==replay::UploadOwner::usb;
  cachedReceived=replay::received;
  cachedActive=replay::active && replay::state!=replay::ended;
  cachedCanBegin=!cachedActive && !cachedUsbSession;
  portEXIT_CRITICAL(&mux);
  char upload[160]{};
  bool processUpload=false;
  portENTER_CRITICAL(&mux);
  if (bleMailbox::pendingSize) {
    memcpy(upload,bleMailbox::pending,bleMailbox::pendingSize+1);
    bleMailbox::pendingSize=0;
    bleMailbox::processing=true;
    processUpload=true;
  }
  portEXIT_CRITICAL(&mux);
  if (processUpload) {
    replay::uploadTick(now);
    const bool accepted=replay::uploadCommand(upload,strlen(upload),now);
    portENTER_CRITICAL(&mux);
    bleMailbox::requestError=!accepted;
    bleMailbox::processing=false;
    cachedLoading=replay::loading;
    cachedUploadSession=replay::uploadOwner==replay::UploadOwner::ble;
    cachedUploadError=replay::uploadError;
    cachedUsbSession=replay::uploadOwner==replay::UploadOwner::usb;
    cachedReceived=replay::received;
    cachedActive=replay::active && replay::state!=replay::ended;
    cachedCanBegin=!cachedActive && !cachedUsbSession;
    portEXIT_CRITICAL(&mux);
  }
  char verb[7];
  portENTER_CRITICAL(&mux);
  memcpy(verb,pending,sizeof verb); pending[0]=0;
  const bool linked=waiting && contacted;
  if (contacted) waiting=false;
  portEXIT_CRITICAL(&mux);
  if(linked) reportMemory("linked");
  if (*verb) result=bench.remote(verb,strlen(verb),now)?"sent":"rejected";
  char text[sizeof snapshot];
  snprintf(text,sizeof text,"%s%s | WiFi:%s setup:%d\n%s used:%s view:%s peak:%s\nheap:%u cmd:%s\n%s",
    replay::active?"RIDE ":"",replay::active?replay::status():bench.mode==MissionBench::live?"GPS":bench.status(),
    connected()?"on":"off",!configured,gpsInput.status(now),gpsInput.used(now),gpsInput.sky.view,
    gpsInput.sky.peak,unsigned(ESP.getFreeHeap()),result,replay::active?replay::latestPerf:"");
  portENTER_CRITICAL(&mux); strcpy(snapshot,text); portEXIT_CRITICAL(&mux);
  return waiting && !replay::active && bench.mode==MissionBench::live;
}
}
