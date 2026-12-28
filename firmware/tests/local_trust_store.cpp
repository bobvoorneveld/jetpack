#include <cassert>
#include <cstddef>
#include <cstdint>
#include <cstring>

#define LOCAL_TRUST_NVS_STUB
using esp_err_t=int;
using nvs_handle_t=int;
constexpr esp_err_t ESP_OK=0,ESP_ERR_NVS_NOT_FOUND=1;
constexpr int NVS_READWRITE=0;
uint8_t saved[512]{};
std::size_t savedSize=0;
bool committed=false;
esp_err_t nvs_open(const char* name,int,nvs_handle_t* handle) {
  assert(!std::strcmp(name,"jp_trust"));*handle=1;return ESP_OK;
}
esp_err_t nvs_set_blob(nvs_handle_t,const char* key,const void* value,std::size_t size) {
  assert(!std::strcmp(key,"record") && size<=sizeof saved);
  std::memcpy(saved,value,size);savedSize=size;return ESP_OK;
}
esp_err_t nvs_get_blob(nvs_handle_t,const char* key,void* value,std::size_t* size) {
  assert(!std::strcmp(key,"record"));
  if (!savedSize) return ESP_ERR_NVS_NOT_FOUND;
  assert(*size>=savedSize);std::memcpy(value,saved,savedSize);*size=savedSize;return ESP_OK;
}
esp_err_t nvs_erase_key(nvs_handle_t,const char* key) {
  assert(!std::strcmp(key,"record"));
  if (!savedSize) return ESP_ERR_NVS_NOT_FOUND;
  savedSize=0;return ESP_OK;
}
esp_err_t nvs_commit(nvs_handle_t) {committed=true;return ESP_OK;}
void nvs_close(nvs_handle_t) {}

#include "../Jetpack/LocalTrustStore.h"

int main() {
  localTrustStore::Record record{};
  std::memcpy(record.id,"09AF12CD",9);
  record.verifierSize=384;
  record.salt[0]=7;record.verifier[383]=9;
  assert(localTrustStore::access(record,true) && committed);
  localTrustStore::Record replacement=record;
  std::memcpy(replacement.id,"FFFFFFFF",9);
  assert(!localTrustStore::access(replacement,true));
  localTrustStore::Record loaded{};
  assert(localTrustStore::access(loaded,false));
  assert(!std::strcmp(loaded.id,"09AF12CD") && loaded.salt[0]==7 && loaded.verifier[383]==9);
  assert(localTrustStore::erase() && !savedSize);
  assert(!localTrustStore::access(loaded,false));
  assert(localTrustStore::erase());
}
