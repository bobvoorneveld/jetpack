struct SerialStub { void print(const char*) {} };
SerialStub Serial;
#include "../Jetpack/BleMailbox.h"
#include <cassert>

int main() {
  auto allowed=[](const char* command,bool saved) {
    return bleMailbox::control(reinterpret_cast<const uint8_t*>(command),std::strlen(command),saved);
  };
  assert(allowed("gps",false));
  assert(!allowed("won",false) && !allowed("woff",false));
  assert(!allowed("woff!",true) && !allowed("wipe",true));
  assert(allowed("woff",true) && allowed("won",true));
  assert(allowed("pair:1800000000",true) && allowed("pstop",true));
  assert(!allowed("pair:1800000000",false) && !allowed("pstop",false));
  assert(!allowed("pair:18000000000",true) && !allowed("pair:180000000x",true));
  assert(!allowed("confirm",true) && !allowed("accept",true));
}
