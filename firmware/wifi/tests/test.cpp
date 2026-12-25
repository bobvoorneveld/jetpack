#include "../JetpackWiFi/Setup.h"
#include <cstdio>
#include <string>
struct Radio {
    int opened=0, stopped=0, joined=0;
    std::string proof;
    void provision(const char* p) { ++opened; proof=p; }
    void stop() { ++stopped; }
    void connectSaved() { ++joined; }
};
#define CHECK(x) if(!(x)){std::fprintf(stderr,"FAIL: %s\n",#x);return 1;}
int main() {
    Radio radio;
    SetupFlow flow;
    flow.start(radio, false, 0, "ABCDEFGHJKLM");
    CHECK(radio.opened==1 && radio.proof=="ABCDEFGHJKLM" && radio.joined==0)
    Radio known;
    SetupFlow reconnect;
    reconnect.start(known,true,0,"");
    CHECK(known.joined==1 && !known.opened)
    flow.tick(radio,false,299999);
    CHECK(!radio.stopped)
    flow.tick(radio,false,300000);
    flow.tick(radio,false,300001);
    CHECK(radio.stopped==1)
    Radio ok;
    SetupFlow fresh;
    fresh.start(ok,false,5,"ABCDEFGHJKLM");
    fresh.tick(ok,true,100);
    CHECK(!fresh.active && ok.stopped==1)
    Radio retry;
    SetupFlow reset;
    reset.start(retry,true,0,"ABCDEFGHIJKL",true);
    CHECK(retry.opened==1 && !retry.joined)
    puts("PASS: provisioning");
}
