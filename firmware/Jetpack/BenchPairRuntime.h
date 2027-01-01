#pragma once
#include "BenchPairFlow.h"
#include "Diagnostics.h"
#include <atomic>
#ifndef PAIR_RUNTIME_HOST
#include "BenchPairClient.h"
#include "BenchPairTLS.h"
#ifdef JETPACK_NVS_SIGNER
#include "BenchPairSigner.h"
#endif
#endif
namespace pairRun {
using namespace benchFlow;
inline benchFlow::Flow flow;
#ifdef JETPACK_NVS_SIGNER
inline benchSigner::NvsSigner signer;
inline benchPair::Client client(signer);
#else
inline benchPair::Client client;
#endif
inline std::atomic<bool> finished{false};
inline Job work;
inline uint32_t launched;
inline uint64_t timestamp;
inline bool success;
inline bool busy(){return flow.active() || flow.running!=Job::none;}
using benchTLS::event;

inline bool startEnrollment() {
#ifdef JETPACK_NVS_SIGNER
  if (!timestamp || !signer.enroll()) return false;
#endif
  return client.start(timestamp);
}

// Exclusive client access until release publication. No network I/O in BLE or loop.
inline void worker(void*) {
  event(16);
  char response[769]{};
  const bool ready=work==Job::create?startEnrollment():
    work==Job::poll?client.poll(timestamp):work==Job::sign?client.accept(timestamp):
    work==Job::cancel && client.cancel(timestamp);
  if (!ready) event(17);
  const int code=ready?benchTLS::post(client.path(),client.body(),client.secret(),timestamp,response,sizeof response):-1;
  int32_t failureDetail=0, expiryDelta=0;
  bool expiryParsed=false;
  success=code>=0 && client.receive(code,response,timestamp+uint32_t(millis()-launched)/1000,
                                    &failureDetail,&expiryDelta,&expiryParsed);
  if (!success && failureDetail) {
    event(27,failureDetail);
    if (expiryParsed) event(27,1000000+expiryDelta);
  }
  sodium_memzero(response,sizeof response);
  finished.store(true,std::memory_order_release);
  vTaskDelete(nullptr);
}
inline void paint() {
  const char* digits=flow.state==State::compare?client.comparison():flow.state==State::lookup?client.lookup():"";
#ifdef PAIR_RUNTIME_HOST
  lcd=digits;
#else
  if (!flow.active()) {drawSplash();return;}
  screenTFT.fillScreen(spaceColor); screenTFT.setTextColor(iceColor);
  screenTFT.setTextSize(2); screenTFT.setCursor(54,58); screenTFT.print("BENCH PAIR");
  if (*digits) {
    screenTFT.setTextSize(4); screenTFT.setCursor(120-12*strlen(digits),103); screenTFT.print(digits);
    screenTFT.setTextSize(2); screenTFT.setCursor(36,159);
    screenTFT.print(flow.state==State::compare?"Match? BOOT":"Enter on web");
  } else {screenTFT.setCursor(54,110);screenTFT.print(flow.label());}
#endif
}
inline void tick(uint32_t now,bool online,bool down) {
  static State shown=State::idle;
  if (!busy()) return;
  if (finished.exchange(false,std::memory_order_acquire)) {
    flow.done(work,success,now,client.expiry(),*client.comparison()!=0);
  } else {
    const Job job=flow.next(now,online,down);
    if (job!=Job::none) {
      work=job; launched=now; timestamp=flow.utc(now);
      event(14);
      if (xTaskCreate(worker,"bench-pair",16384,nullptr,1,nullptr)!=pdPASS) {
        event(15);
        flow.done(job,false,now,0,false);
      }
    }
  }
  if (!busy()) client.clear();
  if (shown!=flow.state) {shown=flow.state;paint();}
}
}
