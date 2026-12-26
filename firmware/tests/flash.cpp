#include "BenchHarness.h"
#include "../Jetpack/Jetpack.ino"

int main() {
  struct Region { uint32_t address,size; };
  Region ota{0xe000,0x2000}, first{0x10000,0x300000}, second{0x310000,0x300000}, store{0x610000,0x9e0000};
  auto layout=[&](uint32_t chip,uint32_t configured,bool fat) {
    return std::string(flashLayout(chip,configured,&ota,&first,&second,&store,fat));
  };
  constexpr uint32_t full=0x1000000, small=0x400000;
  assert(layout(full,full,true)=="FAT16M");
  assert(layout(small,full,true)=="BLOCKED");
  assert(layout(full,small,true)=="BLOCKED");
  assert(layout(full,full,false)=="BLOCKED");
  for (auto region:{&ota,&first,&second,&store}) {
    ++region->address; assert(layout(full,full,true)=="BLOCKED"); --region->address;
    --region->size; assert(layout(full,full,true)=="BLOCKED"); ++region->size;
  }
  first.size=0x140000; second={0x150000,0x140000}; store={0x290000,0x160000};
  assert(layout(full,small,false)=="DEFAULT");
}
