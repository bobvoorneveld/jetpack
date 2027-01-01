#include <cassert>
#include <cstring>
#include <cstdint>
#include <string>
#define PAIR_RUNTIME_HOST
#include "../Jetpack/Diagnostics.h"
namespace benchTLS {
inline void event(uint8_t id,int32_t detail=0){diagnostics::record(0,id,detail,46,19);}
}
static unsigned signs, clears, stops, calls;
static void (*task)(void*);
static uint32_t clockMs;
static bool noMemory;
static bool injectedFailure;
static std::string lcd;
uint32_t millis(){return clockMs;}
void sodium_memzero(void* ptr,size_t n){memset(ptr,0,n);}
int xTaskCreate(void(*fn)(void*),const char*,int,void*,int,void*){assert(!task); if(noMemory)return 0; task=fn;return 1;}
constexpr int pdPASS=1;
void vTaskDelete(void*){task=nullptr;}
#define JETPACK_NVS_SIGNER
namespace benchSigner { struct NvsSigner {
 unsigned attempts = 0;
 bool available = true;
 bool enroll(){++attempts;return available;}
}; }
namespace benchPair { struct Client {
 explicit Client(benchSigner::NvsSigner&) {}
 bool start(uint64_t){return true;} bool poll(uint64_t){return true;}
 bool accept(uint64_t){++signs;return true;} bool cancel(uint64_t){++stops;return true;}
 const char* path(){return "";} const char* body(){return "";} const char* secret(){return "";}
 bool receive(int code,const char*,uint64_t,int32_t* detail=nullptr,int32_t* delta=nullptr,
              bool* parsed=nullptr){
   if (detail) *detail=injectedFailure?6:0;
   if (delta) *delta=injectedFailure?-86400:0;
   if (parsed) *parsed=injectedFailure;
   if (injectedFailure) return false;
   return code==200;
 }
 uint64_t expiry(){return 1800000300;} const char* lookup(){return "01234567";}
 const char* comparison(){return calls==2?"123456":"";}
 void clear(){++clears;}
}; }
namespace benchTLS {int post(const char*,const char*,const char*,uint64_t,char*,size_t){++calls;return 200;}}
#include "../Jetpack/BenchPairRuntime.h"
int main(){
 using namespace pairRun;
 assert(flow.start(1800000000,0));
 tick(0,true,false);assert(task && !calls);task(nullptr);
 assert(signer.attempts==1);
 tick(1,true,false);assert(lcd=="01234567");
 tick(5000,true,false);assert(!task);tick(5001,true,true);assert(task);task(nullptr);
 tick(5010,true,true);assert(lcd=="123456");tick(5200,true,true);assert(!task);
 tick(5300,true,false);tick(5380,true,false);tick(5500,true,true);tick(5580,true,true);
 assert(task && !signs && lcd.empty());task(nullptr);tick(5590,true,true);
 assert(signs==1 && clears==1 && flow.state==benchFlow::State::proof);
 flow={};assert(flow.start(1800000000,0));tick(0,true,false);flow.stop();task(nullptr);
 tick(5,true,false);tick(6,true,false);assert(task);task(nullptr);tick(7,true,false);
 assert(stops==1 && signs==1 && !busy());
 noMemory=false;injectedFailure=true;assert(flow.start(1800000000,0));tick(10,true,false);assert(task);task(nullptr);
 tick(11,true,false);assert(!busy());
 const auto& skew=diagnostics::ring.events[uint8_t(diagnostics::ring.head+98)%100];
 const auto& cause=diagnostics::ring.events[uint8_t(diagnostics::ring.head+99)%100];
 assert(skew.id==27 && skew.detail==6);
 assert(cause.id==27 && cause.detail==913600);
 injectedFailure=false;
 noMemory=true;assert(flow.start(1800000000,0));tick(0,true,false);
 assert(!busy() && flow.state==benchFlow::State::failed);
 const auto& last=diagnostics::ring.events[diagnostics::ring.head-1];
 assert(last.id==15 && last.freeKiB==46 && last.largestKiB==19);
 noMemory=false; signer.available=false; const auto before=calls;
 assert(flow.start(1800000000,0));tick(0,true,false);assert(task);task(nullptr);
 tick(1,true,false);assert(calls==before && !busy());
}
