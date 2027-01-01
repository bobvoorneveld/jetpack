#pragma once

#if defined(JETPACK_PRODUCTION) || ((!defined(BENCH_SIGNER_NVS_STUB) || defined(JETPACK_NVS_SIGNER)) && \
    (!defined(JETPACK_NVS_SIGNER) || !defined(JETPACK_BLE_DEBUG) || !defined(JETPACK_DISPOSABLE_STAGING)))
#error "NVS signing requires a disposable staging BLE debug build"
#endif

#include "BenchPairClient.h"
#include <cstring>
#ifndef BENCH_SIGNER_NVS_STUB
#include <nvs.h>
#endif

namespace benchSigner {

class NvsSigner final : public benchPair::Signer {
public:
    bool enroll() {
        Blob existing{};
        const Load result = load(existing);
        const bool reusable = result == Load::loaded && valid(existing);
        sodium_memzero(&existing, sizeof existing);
        if (result != Load::missing) return reusable;

        Blob created{};
        if (sodium_init() < 0 || crypto_sign_keypair(created.publicKey, created.secretKey) != 0) {
            sodium_memzero(&created, sizeof created);
            return false;
        }
        created.version = version;
        if (!valid(created)) {
            sodium_memzero(&created, sizeof created);
            return false;
        }

        nvs_handle_t handle;
        bool ok = nvs_open(nvsNamespace, NVS_READWRITE, &handle) == ESP_OK;
        if (ok) {
            ok = nvs_set_blob(handle, nvsKey, &created, sizeof created) == ESP_OK &&
                 nvs_commit(handle) == ESP_OK;
            nvs_close(handle);
        }
        if (!ok) {
            sodium_memzero(&created, sizeof created);
            return false;
        }

        Blob verified{};
        const Load readBack = load(verified);
        const bool same = readBack == Load::loaded && valid(verified) &&
            std::memcmp(&created, &verified, sizeof created) == 0;
        sodium_memzero(&created, sizeof created);
        sodium_memzero(&verified, sizeof verified);
        return same;
    }

    bool publicKey(uint8_t (&key)[32]) override {
        Blob blob{};
        const bool ok = load(blob) == Load::loaded && valid(blob);
        if (ok) std::memcpy(key, blob.publicKey, sizeof key);
        sodium_memzero(&blob, sizeof blob);
        return ok;
    }

    bool sign(const uint8_t (&expected)[32], const uint8_t* message, size_t size,
              uint8_t (&signature)[64]) override {
        if (!message && size) return false;
        Blob blob{};
        const bool loaded = load(blob) == Load::loaded;
        const bool matches = loaded && valid(blob) &&
            std::memcmp(expected, blob.publicKey, sizeof blob.publicKey) == 0;
        const bool ok = matches && crypto_sign_detached(signature, nullptr, message, size,
                                                         blob.secretKey) == 0;
        sodium_memzero(&blob, sizeof blob);
        return ok;
    }

private:
    static constexpr uint8_t version = 1;
    static constexpr const char* nvsNamespace = "jp_signer";
    static constexpr const char* nvsKey = "ed25519_v1";
    struct Blob {
        uint8_t version;
        uint8_t publicKey[32];
        uint8_t secretKey[64];
    };
    static_assert(sizeof(Blob) == 97, "signer blob layout must stay exact");
    enum class Load { missing, loaded, error };

    static Load load(Blob& blob) {
        nvs_handle_t handle;
        const auto opened = nvs_open(nvsNamespace, NVS_READONLY, &handle);
        if (opened == ESP_ERR_NVS_NOT_FOUND) return Load::missing;
        if (opened != ESP_OK) return Load::error;
        size_t size = sizeof blob;
        const esp_err_t result = nvs_get_blob(handle, nvsKey, &blob, &size);
        nvs_close(handle);
        if (result == ESP_ERR_NVS_NOT_FOUND) return Load::missing;
        return result == ESP_OK && size == sizeof blob ? Load::loaded : Load::error;
    }

    static bool valid(const Blob& blob) {
        if (blob.version != version || sodium_init() < 0) return false;
        uint8_t derived[32]{};
        uint8_t expanded[64]{};
        const bool ok = crypto_sign_seed_keypair(derived, expanded, blob.secretKey) == 0 &&
            std::memcmp(expanded, blob.secretKey, sizeof expanded) == 0 &&
            std::memcmp(derived, blob.publicKey, sizeof derived) == 0;
        sodium_memzero(expanded, sizeof expanded);
        sodium_memzero(derived, sizeof derived);
        return ok;
    }
};

}
