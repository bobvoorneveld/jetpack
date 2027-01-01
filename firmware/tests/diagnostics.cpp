#include "../Jetpack/Diagnostics.h"
#include <cassert>
#include <cstdint>
#include <cstring>
#include <string>

static std::string read(const char* command) {
  char response[512]{};
  diagnostics::command(command,std::strlen(command),response,sizeof response);
  return response;
}

static std::string readSnapshot(const diagnostics::Snapshot& snapshot) {
  char response[512]{};
  diagnostics::format(snapshot,response,sizeof response);
  return response;
}

int main() {
  static_assert(sizeof(diagnostics::Ring)<=1024,"diagnostic ring exceeds RAM budget");
  diagnostics::reset();
  assert(read("log:0")=="D1:1:1:1");

  diagnostics::record(7,1,42,12,255);
  assert(read("log:0")=="D1:1:2:2;7,1,42,12,255");
  assert(read("log:1")=="D1:1:2:2;7,1,42,12,255");
  assert(read("log:2")=="D1:2:2:2");

  assert(read("log:bad")=="ERR");

  diagnostics::reset();
  for (unsigned i=0;i<105;++i) diagnostics::record(70000+i,2,static_cast<int32_t>(i),300,300);
  assert(read("log:1")=="ERR");
  assert(read("log:8")=="D1:8:13:108;4469,2,5,255,255;4470,2,6,255,255;4471,2,7,255,255;4472,2,8,255,255;4473,2,9,255,255");
  assert(read("log:13")=="D1:13:18:108;4474,2,10,255,255;4475,2,11,255,255;4476,2,12,255,255;4477,2,13,255,255;4478,2,14,255,255");
  assert(read("logclear")=="CLEARED");
  assert(read("log:107")=="ERR");
  assert(read("log:0")=="D1:109:109:109");

  assert(!diagnostics::trustedSessionEstablished(false,false,false));
  assert(!diagnostics::trustedSessionEstablished(false,true,true));
  assert(!diagnostics::trustedSessionEstablished(true,false,true));
  assert(!diagnostics::trustedSessionEstablished(true,true,false));
  assert(diagnostics::trustedSessionEstablished(true,true,true));

  diagnostics::reset();
  diagnostics::record(1,35,123,1,2);
  diagnostics::record(2,36,456,3,4);
  diagnostics::record(3,37,1,5,6);
  assert(read("log:0")=="D1:110:113:113;1,35,123,1,2;2,36,456,3,4;3,37,1,5,6");

  diagnostics::Snapshot snapshot{};
  assert(diagnostics::capture("log:110",7,snapshot));
  assert(readSnapshot(snapshot)=="D1:110:113:113;1,35,123,1,2;2,36,456,3,4;3,37,1,5,6");
  assert(diagnostics::capture("logclear",8,snapshot));
  assert(readSnapshot(snapshot)=="CLEARED");
  assert(read("log:0")=="D1:114:114:114");
  return 0;
}
