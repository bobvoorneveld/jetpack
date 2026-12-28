#pragma once
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <atomic>
#ifndef LOCAL_TRUST_NVS_STUB
#include <nvs.h>
#endif

namespace localTrustStore {
inline std::atomic_flag accessLock=ATOMIC_FLAG_INIT;
struct AccessGuard {
  bool held=!accessLock.test_and_set(std::memory_order_acquire);
  ~AccessGuard() {if (held) accessLock.clear(std::memory_order_release);}
};
constexpr std::size_t saltSize=16;
constexpr std::size_t verifierCapacity=384;
struct Record {
  char id[9]{};
  uint8_t salt[saltSize]{};
  uint16_t verifierSize=0;
  uint8_t verifier[verifierCapacity]{};
};

inline bool valid(const Record& record) {
  if (record.id[8] || !record.verifierSize || record.verifierSize>verifierCapacity) return false;
  for (unsigned i=0;i<8;++i) {
    if (!((record.id[i]>='0' && record.id[i]<='9') ||
          (record.id[i]>='A' && record.id[i]<='F'))) return false;
  }
  return true;
}

inline bool access(Record& record,bool write) {
  AccessGuard guard;
  if (!guard.held) return false;
  nvs_handle_t handle;
  if (nvs_open("jp_trust",NVS_READWRITE,&handle)!=ESP_OK) return false;
  bool ok=false;
  if (write) {
    Record existing{};
    std::size_t existingSize=sizeof existing;
    const esp_err_t found=nvs_get_blob(handle,"record",&existing,&existingSize);
    ok=found==ESP_ERR_NVS_NOT_FOUND && valid(record) &&
      nvs_set_blob(handle,"record",&record,sizeof record)==ESP_OK && nvs_commit(handle)==ESP_OK;
  } else {
    std::size_t size=sizeof record;
    ok=nvs_get_blob(handle,"record",&record,&size)==ESP_OK && size==sizeof record && valid(record);
  }
  nvs_close(handle);
  return ok;
}

inline bool erase() {
  AccessGuard guard;
  if (!guard.held) return false;
  nvs_handle_t handle;
  if (nvs_open("jp_trust",NVS_READWRITE,&handle)!=ESP_OK) return false;
  const esp_err_t erased=nvs_erase_key(handle,"record");
  const bool ok=(erased==ESP_OK || erased==ESP_ERR_NVS_NOT_FOUND) && nvs_commit(handle)==ESP_OK;
  nvs_close(handle);
  return ok;
}
}
