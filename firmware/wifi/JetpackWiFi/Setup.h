#pragma once
#include <stdint.h>
struct SetupFlow {
    uint32_t began=0;
    bool active=false;
    template<class R> void start(R& r, bool saved, uint32_t now, const char* proof, bool retry=false) {
        if(saved && !retry) r.connectSaved();
        else { active=true; began=now; r.provision(proof); }
    }
    template<class R> void tick(R& r, bool connected, uint32_t now) {
        if(active && (connected || now-began>=300000u)) { active=false; r.stop(); }
    }
};
