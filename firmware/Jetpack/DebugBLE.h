#pragma once
// We call IDF directly, bypassing WiFiProv's startup hook. Tell Arduino 4.x
// before setup() to retain controller memory for the authenticated session and
// its physical confirmation button press.
#include <esp32-hal-alloc-ble-mem.h>
#include <esp_wifi.h>
#include <esp_heap_caps.h>
#include "RadioBuffers.h"
#include "Diagnostics.h"
#include "PairQR.h"
#include "BleProof.h"
#include "BleMailbox.h"
#include <esp_event.h>
#include <esp_netif.h>
#include <protocomm_ble.h>
#include <protocomm_security.h>
#include <network_provisioning/manager.h>
#include <network_provisioning/scheme_ble.h>
#include <esp_srp.h>
#include <esp_random.h>
#include "BenchPairRuntime.h"
#include "LocalTrust.h"
#include "LocalTrustStore.h"
#if CORE_DEBUG_LEVEL > 0
#error Disable core logging before provisioning
#endif
namespace debugBLE {
// One physically requested session per boot. Espressif owns the authenticated
// transport; only a bounded mailbox crosses from its BLE task to loop().
inline portMUX_TYPE mux=portMUX_INITIALIZER_UNLOCKED;
inline char pending[96]{},snapshot[320]="WAIT";
inline bool contacted=false,active=false,attempted=false,configured=false;
inline bool cachedLoading=false,cachedUploadSession=false,cachedUploadError=false;
inline bool cachedActive=false,cachedCanBegin=true;
inline bool reserved=false,lostLink=false,temporaryWifi=false;
inline bool savedTrust=false,securityEstablished=false,trustReleased=false,trustLoaded=false;
inline bool cachedSavedTrust=false;
inline localTrust::State cachedTrustState=localTrust::State::off;
inline bool trustQueued=false,trustConflict=false;
inline localTrust::Flow trustFlow;
inline localTrust::Restart trustRestart;
inline localTrust::Recovery trustRecovery;
inline localTrustStore::Record trustRecord{};
inline unsigned cachedReceived=0;
inline uint32_t started;
inline void event(uint8_t id,int32_t detail=0) {
  diagnostics::record(millis()/1000,id,detail,
    heap_caps_get_free_size(MALLOC_CAP_INTERNAL|MALLOC_CAP_8BIT)/1024,
    heap_caps_get_largest_free_block(MALLOC_CAP_INTERNAL|MALLOC_CAP_8BIT)/1024);
}
enum class Diagnostic : uint8_t {
  modeSaved,modeProvisioning,setupError,bleConnected,bleDisconnected,securityOk,
  securityInvalid,securityMismatch,firstStatus,expired
};
inline Diagnostic diagnosticQueue[16]{};
inline uint8_t diagnosticRead=0,diagnosticWrite=0;
inline bool handlersRegistered=false;
inline void queueDiagnostic(Diagnostic event) {
  portENTER_CRITICAL(&mux);
  const uint8_t next=uint8_t((diagnosticWrite+1)%16);
  if (next!=diagnosticRead) {
    diagnosticQueue[diagnosticWrite]=event;
    diagnosticWrite=next;
  }
  portEXIT_CRITICAL(&mux);
}
inline bool takeDiagnostic(Diagnostic& event) {
  portENTER_CRITICAL(&mux);
  if (diagnosticRead==diagnosticWrite) {
    portEXIT_CRITICAL(&mux);
    return false;
  }
  event=diagnosticQueue[diagnosticRead];
  diagnosticRead=uint8_t((diagnosticRead+1)%16);
  portEXIT_CRITICAL(&mux);
  return true;
}
inline const char* diagnosticText(Diagnostic event) {
  switch (event) {
    case Diagnostic::modeSaved: return "MODE_SAVED";
    case Diagnostic::modeProvisioning: return "MODE_PROVISIONING";
    case Diagnostic::setupError: return "SETUP_ERROR";
    case Diagnostic::bleConnected: return "BLE_CONNECTED";
    case Diagnostic::bleDisconnected: return "BLE_DISCONNECTED";
    case Diagnostic::securityOk: return "SECURITY_OK";
    case Diagnostic::securityInvalid: return "SECURITY_INVALID";
    case Diagnostic::securityMismatch: return "SECURITY_MISMATCH";
    case Diagnostic::firstStatus: return "FIRST_STATUS";
    case Diagnostic::expired: return "EXPIRED";
  }
  return "SETUP_ERROR";
}
inline void flushDiagnostic() {
  Diagnostic event;
  if (takeDiagnostic(event)) {
    Serial.print("BLE DIAG ");
    Serial.print(diagnosticText(event));
    Serial.print("\n");
  }
}
inline void protocommBleEvent(void*,esp_event_base_t,int32_t id,void*) {
  if (id==PROTOCOMM_TRANSPORT_BLE_CONNECTED) { queueDiagnostic(Diagnostic::bleConnected); event(2); }
  else if (id==PROTOCOMM_TRANSPORT_BLE_DISCONNECTED) {
    portENTER_CRITICAL(&mux);
    lostLink=true;contacted=false;securityEstablished=false;
    memset(pending,0,sizeof pending);trustQueued=false;
    portEXIT_CRITICAL(&mux);
    queueDiagnostic(Diagnostic::bleDisconnected);
    event(3);
  }
}
inline void protocommSecurityEvent(void*,esp_event_base_t,int32_t id,void*) {
  if (id==PROTOCOMM_SECURITY_SESSION_SETUP_OK) {
    portENTER_CRITICAL(&mux);
    securityEstablished=savedTrust;
    portEXIT_CRITICAL(&mux);
    queueDiagnostic(Diagnostic::securityOk);
    if (savedTrust) event(4);
  }
  else if (id==PROTOCOMM_SECURITY_SESSION_INVALID_SECURITY_PARAMS) queueDiagnostic(Diagnostic::securityInvalid);
  else if (id==PROTOCOMM_SECURITY_SESSION_CREDENTIALS_MISMATCH) queueDiagnostic(Diagnostic::securityMismatch);
}
inline bool registerEventHandlers() {
  if (esp_event_handler_register(PROTOCOMM_TRANSPORT_BLE_EVENT,ESP_EVENT_ANY_ID,protocommBleEvent,nullptr)!=ESP_OK) {
    return false;
  }
  if (esp_event_handler_register(PROTOCOMM_SECURITY_SESSION_EVENT,ESP_EVENT_ANY_ID,protocommSecurityEvent,nullptr)!=ESP_OK) {
    esp_event_handler_unregister(PROTOCOMM_TRANSPORT_BLE_EVENT,ESP_EVENT_ANY_ID,protocommBleEvent);
    return false;
  }
  handlersRegistered=true;
  return true;
}
inline void unregisterEventHandlers() {
  if (!handlersRegistered) return;
  esp_event_handler_unregister(PROTOCOMM_TRANSPORT_BLE_EVENT,ESP_EVENT_ANY_ID,protocommBleEvent);
  esp_event_handler_unregister(PROTOCOMM_SECURITY_SESSION_EVENT,ESP_EVENT_ANY_ID,protocommSecurityEvent);
  handlersRegistered=false;
}
inline esp_err_t request(uint32_t,const uint8_t* data,ssize_t n,uint8_t** out,ssize_t* size,void*) {
  if (!data || n<1 || n>=160 || memchr(data,0,n)) return ESP_ERR_INVALID_ARG;
  auto reply=static_cast<char*>(malloc(sizeof snapshot));
  if (!reply) return ESP_ERR_NO_MEM;
  const bool logCommand=(n>=4 && !memcmp(data,"log:",4)) ||
                        (n==8 && !memcmp(data,"logclear",8));
  if (logCommand) {
    bool allowed=false;
    bool captured=false;
    diagnostics::Snapshot diagnosticSnapshot{};
    portENTER_CRITICAL(&mux);
    allowed=diagnostics::trustedSessionEstablished(savedTrust,securityEstablished,contacted);
    if (allowed) {
      captured=diagnostics::capture(reinterpret_cast<const char*>(data),size_t(n),diagnosticSnapshot);
    }
    portEXIT_CRITICAL(&mux);
    if (!allowed || !captured || !diagnostics::format(diagnosticSnapshot,reply,sizeof snapshot)) {
      strcpy(reply,"ERR");
    }
    *out=reinterpret_cast<uint8_t*>(reply); *size=strlen(reply);
    return ESP_OK;
  }
  bool firstStatus=false;
  portENTER_CRITICAL(&mux);
  if (n==6 && !memcmp(data,"status",6)) {
    firstStatus=!contacted;
    contacted=true;
    // The phone still needs to read this reply after the request callback.
    strcpy(reply,snapshot);
  } else if (cachedTrustState==localTrust::State::saved) {
    strcpy(reply,"BUSY");
  } else if (contacted && n==5 && !memcmp(data,"tstop",5) &&
             (trustQueued || cachedTrustState==localTrust::State::waiting ||
              cachedTrustState==localTrust::State::persisting)) {
    memcpy(pending,data,n);pending[n]=0;trustQueued=false;strcpy(reply,"QUEUED");
  } else if ((trustQueued || cachedTrustState==localTrust::State::waiting ||
              cachedTrustState==localTrust::State::persisting) &&
             !(n==5 && !memcmp(data,"tstop",5))) {
    trustConflict=true;
    strcpy(reply,"BUSY");
  } else if (reserved && !(n==5 && (!memcmp(data,"pstop",5) || !memcmp(data,"tstop",5)))) {
    strcpy(reply,"BUSY");
  } else if (n==1 && data[0]=='?') {
    if (!contacted) strcpy(reply,"BUSY");
    else if (bleMailbox::pendingSize || bleMailbox::processing) strcpy(reply,"WAIT");
    else if (bleMailbox::requestError || cachedUploadError) strcpy(reply,"ERR");
    else snprintf(reply,sizeof snapshot,"OK:%u",cachedReceived);
  } else if (contacted && ((data[0]=='b') || (data[0]=='d') || (data[0]=='e') || (data[0]=='x'))) {
    const bool blocked=bleMailbox::pendingSize || bleMailbox::processing || pending[0] ||
      (data[0]=='b' && (!cachedCanBegin || cachedLoading || cachedUploadSession)) ||
      (data[0]=='x' && !cachedUploadSession && !cachedLoading);
    if (blocked) strcpy(reply,"BUSY");
    else if (!bleMailbox::enqueue(data,size_t(n))) strcpy(reply,"BUSY");
    else strcpy(reply,"QUEUED");
  } else if (contacted && n==79 && !memcmp(data,"trust:",6)) {
    if (!localTrust::validCommand(reinterpret_cast<const char*>(data),size_t(n))) strcpy(reply,"ERR");
    else if (cachedSavedTrust || cachedTrustState!=localTrust::State::off || pending[0] ||
             bleMailbox::pendingSize || bleMailbox::processing) strcpy(reply,"BUSY");
    else {memcpy(pending,data,n);pending[n]=0;trustQueued=true;strcpy(reply,"QUEUED");}
  } else if (contacted && !pending[0] && !bleMailbox::pendingSize && !bleMailbox::processing &&
             !cachedLoading) {
    if (size_t(n)>=sizeof pending || !bleMailbox::control(data,size_t(n),configured)) strcpy(reply,"ERR");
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
  if (firstStatus) queueDiagnostic(Diagnostic::firstStatus);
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
  auto setupError=[]() { queueDiagnostic(Diagnostic::setupError); return false; };
  reportMemory("before-wifi");
  // Use the same IDF network stack as the provisioning manager. The Arduino
  // WiFi wrapper plus the renderer exceeds the default application partition.
  if (esp_netif_init()!=ESP_OK) return setupError();
  auto events=esp_event_loop_create_default();
  if (events!=ESP_OK && events!=ESP_ERR_INVALID_STATE) return setupError();
  station=esp_netif_create_default_wifi_sta();
  wifi_init_config_t wifi=WIFI_INIT_CONFIG_DEFAULT();
  prepareBuffers(wifi);
  if (!station || esp_wifi_init(&wifi)!=ESP_OK || esp_wifi_set_mode(WIFI_MODE_STA)!=ESP_OK ||
      esp_wifi_start()!=ESP_OK) return setupError();
  network_prov_mgr_config_t config{};
  config.scheme=network_prov_scheme_ble;
  config.mode=NETWORK_PROV_MODE_SESSION_ONLY;
  const bool managerInitialized=network_prov_mgr_init(config)==ESP_OK;
  if (!managerInitialized) return setupError();
  // Already configured: keep the saved network, expose only local controls.
  static network_prov_security2_params_t params{};
  char *salt=nullptr,*verifier=nullptr;
  int length=0;
  if (savedTrust) {
    snprintf(name,18,"PROV_JPT%s",trustRecord.id);
  } else {
    generateBleProof(code);
    snprintf(name,16,"PROV_JP%04X",unsigned(esp_random()&65535));
  }
  bool ok=network_prov_mgr_is_wifi_provisioned(&configured)==ESP_OK &&
    (configured || network_prov_mgr_enable_provisioning()==ESP_OK);
  if (ok && savedTrust) {
    params={reinterpret_cast<char*>(trustRecord.salt),uint16_t(sizeof trustRecord.salt),
      reinterpret_cast<char*>(trustRecord.verifier),trustRecord.verifierSize};
  } else if (ok) {
    ok=esp_srp_gen_salt_verifier("wifiprov",8,code,bleProofLength,&salt,16,&verifier,&length)==ESP_OK;
    if (ok) params={salt,16,verifier,uint16_t(length)};
  }
  if(ok) {
    reportMemory("before-ble");
    ok=network_prov_mgr_endpoint_create("jp-debug")==ESP_OK &&
       registerEventHandlers() &&
       network_prov_mgr_start_provisioning(NETWORK_PROV_SECURITY_2,&params,name,nullptr)==ESP_OK &&
       network_prov_mgr_endpoint_register("jp-debug",request,nullptr)==ESP_OK;
    reportMemory(ok?"ready":"failed");
  }
  if (!ok) {
    unregisterEventHandlers();
    if (managerInitialized) network_prov_mgr_deinit();
    free(salt); free(verifier);
    queueDiagnostic(Diagnostic::setupError);
    return false;
  }
  queueDiagnostic(configured?Diagnostic::modeSaved:Diagnostic::modeProvisioning);
  if (configured) {
    event(31);
    if (esp_wifi_connect()!=ESP_OK) event(32);
  }
  return true;
}
inline bool tick(uint32_t now) {
  static bool waiting=false;
  static const char* result="-";
  flushDiagnostic();
  if (!trustLoaded) {
    savedTrust=localTrustStore::access(trustRecord,false);
    cachedSavedTrust=savedTrust;
    trustLoaded=true;
  }
  if (!attempted) {
    if (replay::active || replay::loading || bench.mode!=MissionBench::live) return false;
    attempted=true;
    char proof[bleProofLength+1]{},name[18]{},display[bleProofDisplayLength+1]{};
    if (!start(proof,name)) {Serial.print("BLE START FAILED\n"); return false;}
    active=waiting=true; started=millis();
    if (!savedTrust) {
      screenTFT.fillScreen(spaceColor); screenTFT.setTextSize(1); screenTFT.setTextColor(iceColor);
      screenTFT.setCursor(87,22); screenTFT.print(name);
      formatBleProofDisplay(proof,display,sizeof display);
      screenTFT.setCursor(93,210); screenTFT.print(display);
      screenTFT.setTextSize(2);
      drawPairQR(name,proof);
      reportMemory("after-qr");
    }
    return !savedTrust;
  }
  if (!active) {
    if (pairRun::busy()) pairRun::tick(now,false,false);
    return false;
  }
  if (!savedTrust && uint32_t(now-started)>=900000) {
    pairRun::flow.stop();
    if (temporaryWifi) esp_wifi_disconnect();
    active=false; unregisterEventHandlers(); network_prov_mgr_deinit();
    drawSplash();
    queueDiagnostic(Diagnostic::expired);
    return false;
  }
  replay::uploadTick(now);
  portENTER_CRITICAL(&mux);
  cachedLoading=replay::loading;
  cachedUploadSession=replay::uploadOwner==replay::UploadOwner::ble;
  cachedUploadError=replay::uploadError;
  cachedReceived=replay::received;
  cachedActive=replay::active && replay::state!=replay::ended;
  cachedCanBegin=!cachedActive;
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
    cachedReceived=replay::received;
    cachedActive=replay::active && replay::state!=replay::ended;
    cachedCanBegin=!cachedActive;
    portEXIT_CRITICAL(&mux);
  }
  char verb[sizeof pending];
  portENTER_CRITICAL(&mux);
  memcpy(verb,pending,sizeof verb); memset(pending,0,sizeof pending);
  if (!strncmp(verb,"pair:",5)) reserved=true;
  const bool disconnected=lostLink; lostLink=false;
  const bool conflict=trustConflict;trustConflict=false;
  const bool linked=waiting && contacted;
  if (contacted) waiting=false;
  portEXIT_CRITICAL(&mux);
  if(linked) reportMemory("linked");
  if (disconnected) trustFlow.disconnect();
  if (conflict) trustFlow.fail(now);
  const bool available=!replay::active && !replay::loading &&
    bench.mode==MissionBench::live;
  const bool pairAvailable=configured && available;
  const bool trustEligible=available && !pairRun::busy() && !savedTrust;
  if (disconnected || !available) pairRun::flow.stop();
  if (!strncmp(verb,"trust:",6)) {
    trustFlow.random=esp_random();
    if (trustFlow.begin(verb,strlen(verb),now,trustEligible)) {
      trustReleased=false;
      char compare[7];snprintf(compare,sizeof compare,"%06u",unsigned(trustFlow.code));
      screenTFT.fillScreen(spaceColor);screenTFT.setTextColor(iceColor);screenTFT.setTextSize(3);
      screenTFT.setCursor(66,108);screenTFT.print(compare);
      result="sent";
    } else result="rejected";
  } else if (!strcmp(verb,"tstop")) {
    trustFlow.cancel();trustReleased=false;result="sent";
  } else if (!strncmp(verb,"pair:",5)) {
    event(11);
    const bool accepted=pairAvailable && !disconnected && uint32_t(now-started)<590000 &&
      pairRun::flow.start(strtoull(verb+5,nullptr,10),now);
    event(accepted?12:13);
    result=accepted?"sent":"rejected";
    if (accepted && !connected()) {
      temporaryWifi=true;event(31);
      if (esp_wifi_connect()!=ESP_OK) event(32);
    }
  } else if (!strcmp(verb,"pstop")) {
    pairRun::flow.stop();result=pairRun::flow.state==benchFlow::State::cancelling?"sent":"rejected";
  } else if (configured && !strcmp(verb,"woff")) result=esp_wifi_disconnect()==ESP_OK?"sent":"rejected";
  else if (configured && !strcmp(verb,"won")) {
    event(31);
    const bool ok=esp_wifi_connect()==ESP_OK;
    if (!ok) event(32);
    result=ok?"sent":"rejected";
  }
  else if (*verb) result=bench.remote(verb,strlen(verb),now)?"sent":"rejected";
  memset(verb,0,sizeof verb);
  pairRun::tick(now,connected(),digitalRead(0)==LOW);
  static benchFlow::State pairState=benchFlow::State::idle;
  if (pairState!=pairRun::flow.state) {
    pairState=pairRun::flow.state;
    if (pairState==benchFlow::State::failed) event(27);
    else if (pairState==benchFlow::State::expired) event(28);
    else if (pairState==benchFlow::State::proof) event(29);
    else if (pairState==benchFlow::State::cancelled) event(30);
  }
  const bool pairing=pairRun::busy();
  static bool wifiWasConnected=false;
  const bool wifiNow=connected();
  if (wifiNow!=wifiWasConnected) {
    wifiWasConnected=wifiNow;
    event(wifiNow?5:6);
  }
  const bool buttonPressed=digitalRead(0)==LOW;
  if (trustFlow.state==localTrust::State::waiting) {
    if (!buttonPressed) trustReleased=true;
    if (trustFlow.confirm(now,buttonPressed && trustReleased)) {
      char* salt=nullptr,*verifier=nullptr;int verifierSize=0;
      const bool generated=esp_srp_gen_salt_verifier("wifiprov",8,trustFlow.credentials.secret,64,
        &salt,localTrustStore::saltSize,&verifier,&verifierSize)==ESP_OK;
      bool stored=false;
      if (generated && verifierSize>0 && std::size_t(verifierSize)<=localTrustStore::verifierCapacity) {
        localTrustStore::Record record{};
        memcpy(record.id,trustFlow.credentials.id,sizeof record.id);
        memcpy(record.salt,salt,sizeof record.salt);
        record.verifierSize=uint16_t(verifierSize);
        memcpy(record.verifier,verifier,std::size_t(verifierSize));
        stored=localTrustStore::access(record,true);
      }
      free(salt);free(verifier);
      const uint32_t savedAt=millis();
      trustFlow.persisted(stored,savedAt);
      if (stored) {
        trustRestart.arm(savedAt,true,true,uint32_t(savedAt-started)<900000);
        screenTFT.fillScreen(spaceColor);screenTFT.setTextColor(iceColor);screenTFT.setTextSize(2);
        screenTFT.setCursor(60,80);screenTFT.print("OPGESLAGEN");
        screenTFT.setCursor(54,116);screenTFT.print("AUTOMATISCH");
        screenTFT.setCursor(54,140);screenTFT.print("HERSTARTEN");
      }
    }
  }
  trustFlow.expire(millis());
  if (trustFlow.stopService) {
    active=false;unregisterEventHandlers();network_prov_mgr_deinit();drawSplash();
    return false;
  }
  const bool recoveryEligible=savedTrust && bench.mode==MissionBench::live && !replay::active &&
    !replay::loading && !pairing && trustFlow.state==localTrust::State::off;
  const bool revokeTrust=trustRecovery.tick(now,buttonPressed,recoveryEligible);
  if (trustRecovery.takePrompt()) {
    screenTFT.fillScreen(spaceColor);screenTFT.setTextColor(iceColor);screenTFT.setTextSize(2);
    screenTFT.setCursor(64,88);screenTFT.print("VERWIJDER");
    screenTFT.setCursor(64,112);screenTFT.print("TELEFOON?");
    screenTFT.setTextSize(1);screenTFT.setCursor(43,148);screenTFT.print("LAAT LOS, DRUK OPNIEUW");
  }
  if (trustRecovery.takeDismiss()) drawSplash();
  if (revokeTrust) {
    if (localTrustStore::erase()) {
      savedTrust=false;memset(&trustRecord,0,sizeof trustRecord);
      active=false;unregisterEventHandlers();network_prov_mgr_deinit();
    }
    drawSplash();
  }
  if (!pairing && temporaryWifi) {esp_wifi_disconnect();temporaryWifi=false;}
  char text[sizeof snapshot];
  char trust[24]="lt:off";
  if (savedTrust) strcpy(trust,"lt:trusted");
  else if (trustFlow.state==localTrust::State::waiting || trustFlow.state==localTrust::State::persisting)
    snprintf(trust,sizeof trust,"lt:wait:%06u",unsigned(trustFlow.code));
  else if (trustFlow.state==localTrust::State::saved) strcpy(trust,"lt:saved");
  else if (trustFlow.state==localTrust::State::error) strcpy(trust,"lt:error");
  else if (trustEligible) strcpy(trust,"lt:open");
  snprintf(text,sizeof text,"%s%s | WiFi:%s setup:%d wc:%d pc:%d ps:%s %s\n%s used:%s view:%s peak:%s\nheap:%u cmd:%s\n%s",
    replay::active?"RIDE ":"",replay::active?replay::status():bench.mode==MissionBench::live?"GPS":bench.status(),
    connected()?"on":"off",!configured,configured,pairing || (pairAvailable && uint32_t(now-started)<590000),
    pairRun::flow.label(),trust,gpsInput.status(now),gpsInput.used(now),gpsInput.sky.view,
    gpsInput.sky.peak,unsigned(ESP.getFreeHeap()),result,replay::active?replay::latestPerf:"");
  portENTER_CRITICAL(&mux);
  reserved=pairing;trustQueued=false;cachedSavedTrust=savedTrust;
  cachedTrustState=trustFlow.state;strcpy(snapshot,text);
  portEXIT_CRITICAL(&mux);
  return pairing || trustRecovery.awaitingRelease || trustRecovery.awaitingConfirm ||
    trustFlow.state==localTrust::State::waiting || trustFlow.state==localTrust::State::persisting ||
    trustFlow.state==localTrust::State::saved ||
    (!savedTrust && waiting && !replay::active && bench.mode==MissionBench::live);
}
inline bool restartPending() {return trustRestart.pending();}
inline bool restartReady(uint32_t now) {
  const bool idle=bench.mode==MissionBench::live && !replay::active && !replay::loading &&
    replay::uploadOwner==replay::UploadOwner::none && !pairRun::busy();
  return trustRestart.ready(now,digitalRead(0)==LOW,idle);
}
}
