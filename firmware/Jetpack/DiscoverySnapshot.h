#pragma once

#include <cstddef>
#include <cstdint>

namespace discovery {

struct Cell {
  int32_t q;
  int32_t r;
};

enum class Layer : uint8_t {
  sparks=0,
  sectors=1
};

struct Cells {
  const Cell* cells;
  uint16_t count;
};

struct Snapshot {
  uint64_t generation;
  Cells sparks;
  Cells sectors;
};

// This receiver accepts only the already-authenticated, integrity-checked
// snapshot handoff. It does not merge with local or unsynced discoveries.
template <size_t Capacity>
class SnapshotReceiver final {
  static_assert(Capacity>0,"snapshot capacity must be positive");
  static_assert(Capacity<=UINT16_MAX,"snapshot capacity must fit its count");

  struct Slot {
    Cell sparks[Capacity];
    Cell sectors[Capacity];
    uint16_t sparkCount=0;
    uint16_t sectorCount=0;
    uint64_t generation=0;
  };

  Slot slots_[2]{};
  uint8_t active_=0;
  uint32_t trustedBinding_;
  bool receiving_=false;
  bool failed_=false;
  uint16_t expectedSparks_=0;
  uint16_t expectedSectors_=0;

  static bool after(const Cell& previous,const Cell& next) {
    return next.q>previous.q || (next.q==previous.q && next.r>previous.r);
  }

  Slot& pending() { return slots_[active_^1u]; }
  const Slot& current() const { return slots_[active_]; }

  bool validLayer(Layer layer) const {
    return layer==Layer::sparks || layer==Layer::sectors;
  }

public:
  explicit SnapshotReceiver(uint32_t trustedBinding)
    : trustedBinding_(trustedBinding) {}

  SnapshotReceiver(const SnapshotReceiver&)=delete;
  SnapshotReceiver& operator=(const SnapshotReceiver&)=delete;
  SnapshotReceiver(SnapshotReceiver&&)=delete;
  SnapshotReceiver& operator=(SnapshotReceiver&&)=delete;

  bool begin(uint32_t trustedBinding,uint64_t sparkCount,uint64_t sectorCount,
             uint64_t generation) {
    if (receiving_ || trustedBinding==0 || trustedBinding!=trustedBinding_ || generation==0 ||
        generation<=current().generation || sparkCount>Capacity ||
        sectorCount>Capacity) return false;

    Slot& slot=pending();
    slot.sparkCount=0;
    slot.sectorCount=0;
    slot.generation=generation;
    expectedSparks_=static_cast<uint16_t>(sparkCount);
    expectedSectors_=static_cast<uint16_t>(sectorCount);
    failed_=false;
    receiving_=true;
    return true;
  }

  bool push(Layer layer,Cell cell) {
    if (!receiving_ || failed_ || !validLayer(layer)) {
      failed_=true;
      return false;
    }

    Slot& slot=pending();
    Cell* destination=nullptr;
    uint16_t* count=nullptr;
    uint16_t expected=0;
    if (layer==Layer::sparks) {
      destination=slot.sparks;
      count=&slot.sparkCount;
      expected=expectedSparks_;
    } else if (layer==Layer::sectors) {
      destination=slot.sectors;
      count=&slot.sectorCount;
      expected=expectedSectors_;
    }

    if (*count>=expected || (*count && !after(destination[*count-1],cell))) {
      failed_=true;
      return false;
    }
    destination[*count]=cell;
    ++*count;
    return true;
  }

  bool commit(bool integrityValid) {
    if (!receiving_) return false;
    const Slot& slot=pending();
    const bool complete=!failed_ && integrityValid &&
      slot.sparkCount==expectedSparks_ && slot.sectorCount==expectedSectors_ &&
      slot.generation>current().generation && slot.generation!=0;
    receiving_=false;
    if (!complete) return false;
    active_^=1u;
    return true;
  }

  void abort() {
    receiving_=false;
    failed_=false;
  }

  bool valid() const { return current().generation!=0; }
  bool receiving() const { return receiving_; }

  // Borrowed view; discard before the next successful commit or owner change.
  Snapshot snapshot() const {
    const Slot& slot=current();
    return Snapshot{slot.generation,
      Cells{slot.sparks,slot.sparkCount},
      Cells{slot.sectors,slot.sectorCount}};
  }
};

} // namespace discovery
