#include "../Jetpack/DiscoverySnapshot.h"

#include <cassert>
#include <cstdint>
#include <cstdio>
#include <initializer_list>
#include <type_traits>

using discovery::Cell;
using discovery::Layer;
using discovery::SnapshotReceiver;

static void assertCell(const Cell& cell,int32_t q,int32_t r) {
  assert(cell.q==q && cell.r==r);
}

int main() {
  SnapshotReceiver<4> receiver(0x55AAu);
  assert(!receiver.valid());

  assert(receiver.begin(0x55AAu,2,1,7));
  assert(receiver.push(Layer::sparks,{1,2}));
  assert(receiver.push(Layer::sparks,{2,2}));
  assert(receiver.push(Layer::sectors,{-3,4}));
  assert(receiver.commit(true));
  const auto first=receiver.snapshot();
  assert(first.generation==7 && first.sparks.count==2 && first.sectors.count==1);
  assertCell(first.sparks.cells[0],1,2);
  assertCell(first.sectors.cells[0],-3,4);

  uint64_t oversized=65536;
  assert(!receiver.begin(0x55AAu,oversized,0,8));
  assert(!receiver.begin(0x55AAu,0,oversized,8));
  SnapshotReceiver<1> unbound(0);
  assert(!unbound.begin(0,0,0,1));
  assert(!receiver.begin(0x55AAu,0,0,6));
  assert(receiver.begin(0x55AAu,2,1,8));
  assert(receiver.push(Layer::sparks,{-1,-2}));
  assertCell(receiver.snapshot().sparks.cells[0],1,2);
  assert(!receiver.commit(true));
  for (int r : {2,1}) {
    assert(receiver.begin(0x55AAu,2,0,8));
    assert(receiver.push(Layer::sparks,{1,2}));
    assert(!receiver.push(Layer::sparks,{1,r}));
    assert(!receiver.commit(true));
  }
  assert(receiver.begin(0x55AAu,1,1,8));
  assert(receiver.push(Layer::sparks,{-1,2}));
  assert(receiver.push(Layer::sectors,{-1,2}));
  receiver.abort();
  assert(!receiver.commit(true));
  assertCell(receiver.snapshot().sectors.cells[0],-3,4);

  assert(receiver.begin(0x55AAu,1,0,8));
  assert(receiver.push(Layer::sparks,{2,1}));
  assert(!receiver.push(Layer::sparks,{2,1}));
  assert(!receiver.commit(true));
  assert(receiver.snapshot().generation==7);

  assert(receiver.begin(0x55AAu,0,0,8));
  assert(receiver.commit(true));
  assert(receiver.snapshot().generation==8);
  assert(receiver.snapshot().sparks.count==0 && receiver.snapshot().sectors.count==0);

  assert(!receiver.begin(0x55AAu,0,0,8));
  assert(receiver.snapshot().generation==8);

  assert(receiver.begin(0x55AAu,0,0,9));
  assert(!receiver.commit(false));
  assert(receiver.snapshot().generation==8);

  assert(!receiver.begin(0x1234u,0,0,9));
  assert(!receiver.begin(0x55AAu,5,0,9));

  assert(receiver.begin(0x55AAu,1,0,9));
  assert(receiver.push(Layer::sparks,{0,0}));
  receiver.abort();
  assert(receiver.snapshot().generation==8);

  assert(receiver.begin(0x55AAu,0,0,9));
  assert(!receiver.push(static_cast<Layer>(9),{0,0}));
  assert(!receiver.commit(true));
  assert(receiver.snapshot().generation==8);

  static_assert(!std::is_copy_constructible<SnapshotReceiver<4>>::value,"receiver must not copy");
  static_assert(!std::is_copy_assignable<SnapshotReceiver<4>>::value,"receiver must not copy");
  std::puts("PASS: trusted double-buffered discovery snapshots reject bad transfers");
}
