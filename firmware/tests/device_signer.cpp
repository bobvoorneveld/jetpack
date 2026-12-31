#include <cassert>
#include <cstddef>
#include <cstdint>
#include <cstring>

using Byte = unsigned char;
#define BENCH_PAIR_TEST_ABI
constexpr int sodium_base64_VARIANT_ORIGINAL = 1;
void sodium_memzero(void*, size_t);
int sodium_init();
int crypto_sign_keypair(Byte*, Byte*);
int crypto_sign_seed_keypair(Byte*, Byte*, const Byte*);
int crypto_sign_detached(Byte*, unsigned long long*, const Byte*, unsigned long long, const Byte*);
int crypto_hash_sha256(Byte*, const Byte*, size_t);
int sodium_bin2base64(char*, size_t, const Byte*, size_t, int);
int sodium_base642bin(Byte*, size_t, const char*, size_t, const char*, size_t*, const char**, int);

#define BENCH_SIGNER_NVS_STUB
using esp_err_t = int;
using nvs_handle_t = int;
constexpr esp_err_t ESP_OK = 0;
constexpr esp_err_t ESP_ERR_NVS_NOT_FOUND = 1;
constexpr esp_err_t ESP_FAIL = 2;
constexpr int NVS_READONLY = 0;
constexpr int NVS_READWRITE = 1;

Byte stored[97]{};
size_t storedSize = 0;
bool committed = false;
bool failOpen = false;
bool failCommit = false;
unsigned keypairs = 0;

esp_err_t nvs_open(const char* name, int mode, nvs_handle_t* handle) {
    assert(!std::strcmp(name, "jp_signer"));
    assert(mode == NVS_READONLY || mode == NVS_READWRITE);
    if (failOpen) return ESP_FAIL;
    if (!storedSize && mode == NVS_READONLY) return ESP_ERR_NVS_NOT_FOUND;
    *handle = 1;
    return ESP_OK;
}
esp_err_t nvs_get_blob(nvs_handle_t, const char* key, void* value, size_t* size) {
    assert(!std::strcmp(key, "ed25519_v1"));
    if (!storedSize) return ESP_ERR_NVS_NOT_FOUND;
    if (*size < storedSize) return ESP_FAIL;
    std::memcpy(value, stored, storedSize);
    *size = storedSize;
    return ESP_OK;
}
esp_err_t nvs_set_blob(nvs_handle_t, const char* key, const void* value, size_t size) {
    assert(!std::strcmp(key, "ed25519_v1"));
    if (size != sizeof stored) return ESP_FAIL;
    std::memcpy(stored, value, size);
    storedSize = size;
    return ESP_OK;
}
esp_err_t nvs_commit(nvs_handle_t) {
    committed = true;
    return failCommit ? ESP_FAIL : ESP_OK;
}
void nvs_close(nvs_handle_t) {}

#include "../Jetpack/BenchPairSigner.h"

void sodium_memzero(void* value, size_t size) { std::memset(value, 0, size); }
int sodium_init() { return 0; }
int crypto_sign_keypair(Byte* publicKey, Byte* secretKey) {
    ++keypairs;
    std::memset(publicKey, 0x11, 32);
    std::memset(secretKey, 0x22, 64);
    return 0;
}
int crypto_sign_seed_keypair(Byte* pk, Byte* sk, const Byte* seed) {
    std::memset(pk, seed[0] == 0x22 ? 0x11 : 0x12, 32);
    std::memset(sk, 0x22, 64);
    return 0;
}
int crypto_sign_detached(Byte* signature, unsigned long long*, const Byte*, unsigned long long,
                         const Byte* secretKey) {
    assert(secretKey[0] == 0x22);
    std::memset(signature, 0x33, 64);
    return 0;
}
int crypto_hash_sha256(Byte* output, const Byte*, size_t) {
    std::memset(output, 0x11, 32);
    return 0;
}
int sodium_bin2base64(char* output, size_t, const Byte*, size_t, int) {
    output[0] = 0;
    return 0;
}
int sodium_base642bin(Byte*, size_t, const char*, size_t, const char*, size_t*, const char**, int) {
    return -1;
}

int main() {
    benchSigner::NvsSigner signer;
    Byte publicKey[32]{};
    assert(!signer.publicKey(publicKey) && keypairs == 0);
    assert(signer.enroll());
    assert(committed && storedSize == sizeof stored && signer.publicKey(publicKey));
    assert(publicKey[0] == 0x11 && keypairs == 1);
    benchSigner::NvsSigner restarted;
    assert(restarted.enroll() && keypairs == 1);
    stored[33] ^= 1;
    assert(!restarted.publicKey(publicKey) && !restarted.enroll());
    stored[33] ^= 1;

    Byte signature[64]{};
    Byte expected[32]{};
    std::memset(expected, 0x11, sizeof expected);
    assert(signer.sign(expected, reinterpret_cast<const Byte*>("message"), 7, signature));
    assert(signature[0] == 0x33 && keypairs == 1);
    expected[0] = 0x12;
    assert(!signer.sign(expected, reinterpret_cast<const Byte*>("message"), 7, signature));

    stored[0] = 2;
    assert(!signer.publicKey(publicKey));
    stored[0] = 1;
    storedSize = sizeof stored - 1;
    assert(!signer.publicKey(publicKey));
    assert(!signer.enroll() && keypairs == 1);
    storedSize = 0;
    failOpen = true;
    assert(!signer.enroll() && keypairs == 1);
    failOpen = false;
    failCommit = true;
    assert(!signer.enroll());
}
