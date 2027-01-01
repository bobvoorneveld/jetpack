#pragma once
// Temporary #33 staging bench only. Caller supplies fresh authenticated Unix seconds.
#include <stdint.h>
#include <string.h>
#include <time.h>
#include <tuple>
#include "Diagnostics.h"
#ifdef ESP_PLATFORM
#include <esp_http_client.h>
#include <esp_crt_bundle.h>
#include <esp_log.h>
#include <mbedtls/ssl.h>
#ifndef CONFIG_MBEDTLS_CERTIFICATE_BUNDLE
#error "Pairing requires the ESP certificate bundle"
#endif
// IDF 6.1.1 esp_crt_bundle.c exports this callback but not its declaration.
extern "C" int esp_crt_verify_callback(void*, mbedtls_x509_crt*, int, uint32_t*);
#endif

namespace benchTLS {
#ifdef ESP_PLATFORM
inline void event(uint8_t id,int32_t detail=0) {
    constexpr uint32_t caps=MALLOC_CAP_INTERNAL|MALLOC_CAP_8BIT;
    diagnostics::record(millis()/1000,id,detail,heap_caps_get_free_size(caps)/1024,
                        heap_caps_get_largest_free_block(caps)/1024);
}
#endif
// crt_bundle_attach has no user context. Synchronous open runs on this task.
inline thread_local tm* clockUTC = nullptr;
inline int verify(void* context, mbedtls_x509_crt* cert, int depth, uint32_t* flags) {
    auto t = static_cast<const tm*>(context);
    if (!t || !cert || !flags) return MBEDTLS_ERR_X509_FATAL_ERROR;
#ifdef CONFIG_MBEDTLS_CERTIFICATE_BUNDLE_CROSS_SIGNED_VERIFY
    // IDF synthesizes a key-only trust anchor, never a peer certificate.
    if (depth > 0 && !cert->raw.p && !cert->valid_from.year && !cert->valid_to.year) {
        const int result=esp_crt_verify_callback(nullptr, cert, depth, flags);
        event(34,static_cast<int32_t>(*flags));
        return result;
    }
#endif
    const auto now = std::make_tuple(t->tm_year+1900, t->tm_mon+1, t->tm_mday,
                                     t->tm_hour, t->tm_min, t->tm_sec);
    auto date = [](const mbedtls_x509_time& d) {
        return std::tie(d.year, d.mon, d.day, d.hour, d.min, d.sec);
    };
    if (now < date(cert->valid_from) || now > date(cert->valid_to)) {
        event(34,static_cast<int32_t>(*flags));
        return MBEDTLS_ERR_X509_FATAL_ERROR;
    }
    const int result=esp_crt_verify_callback(nullptr, cert, depth, flags);
    event(34,static_cast<int32_t>(*flags));
    return result;
}
inline esp_err_t attach(void* conf) {
    const auto result = esp_crt_bundle_attach(conf);
    // esp-tls ignores the return value; install a rejecting callback even on failure.
    mbedtls_ssl_conf_verify(static_cast<mbedtls_ssl_config*>(conf), verify,
                            result == ESP_OK ? clockUTC : nullptr);
    return result;
}
inline bool deviceSecret(const char* s) {
    // Canonical padded encoding of exactly 32 bytes, including zero pad bits.
    return strlen(s) == 44 && s[43] == '=' && strchr("AEIMQUYcgkosw048", s[42]) &&
        strspn(s, "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/") == 43;
}

#ifdef JETPACK_MISSION_SYNC
struct RawHeader { const char* name; const char* value; };

inline bool deviceToken(const char* s) {
    return s && strlen(s) == 43 && strspn(s, "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/") == 43;
}

// Binary Mission POST with the same trust bundle and synchronous clock as pairing.
inline int postRaw(const char* path, const uint8_t* body, size_t bodySize,
                   const RawHeader* headers, size_t headerCount, const char* token,
                   uint64_t utc, char* response, size_t capacity) {
    if (!response || !capacity || !path || (!body && bodySize) || !headers || !deviceToken(token) ||
        (strcmp(path, "/v1/missions/append") && strcmp(path, "/v1/missions/finalize")) ||
        bodySize > INT32_MAX || capacity > INT32_MAX || !utc || clockUTC)
        return -1;
    response[0] = 0;
    const time_t seconds = static_cast<time_t>(utc);
    tm now{};
    if (static_cast<uint64_t>(seconds) != utc || !gmtime_r(&seconds, &now)) return -1;
    esp_log_level_set("HTTP_CLIENT", ESP_LOG_NONE);
    if (esp_log_level_get("HTTP_CLIENT") != ESP_LOG_NONE) return -1;
    esp_http_client_config_t cfg{};
    cfg.host = "staging.jetpack.bobvoorneveld.nl";
    cfg.path = path;
    cfg.method = HTTP_METHOD_POST;
    cfg.transport_type = HTTP_TRANSPORT_OVER_SSL;
    cfg.crt_bundle_attach = attach;
    cfg.disable_auto_redirect = true;
    cfg.timeout_ms = 7000;
    auto client = esp_http_client_init(&cfg);
    if (!client) return -1;
    char auth[51] = "Bearer ";
    memcpy(auth + 7, token, 43); auth[50] = 0;
    int result = -1;
    bool configured = esp_http_client_set_header(client, "Authorization", auth) == ESP_OK &&
                      esp_http_client_set_header(client, "Cache-Control", "no-store") == ESP_OK;
    for (size_t i = 0; configured && i != headerCount; ++i)
        configured = headers[i].name && headers[i].value &&
                     esp_http_client_set_header(client, headers[i].name, headers[i].value) == ESP_OK;
    if (configured) {
        clockUTC = &now;
        event(18);
        const auto opened = esp_http_client_open(client, static_cast<int>(bodySize));
        clockUTC = nullptr;
        if (opened != ESP_OK) {
            event(19, opened); event(20, opened);
            // Read the client errno first: the TLS getter consumes the error state.
            const int socketError = esp_http_client_get_errno(client);
            int code = 0, flags = 0;
            const auto tlsError = esp_http_client_get_and_clear_last_tls_error(client, &code, &flags);
            event(38, socketError);
            event(39, tlsError);
            if (code) event(40, code);
            if (flags) event(41, flags);
        } else {
            event(33); event(21);
            const int written = bodySize ? esp_http_client_write(client, reinterpret_cast<const char*>(body), static_cast<int>(bodySize)) : 0;
            if (written != static_cast<int>(bodySize)) event(22, written);
            else if (esp_http_client_fetch_headers(client) < 0) event(24);
            else {
                result = esp_http_client_get_status_code(client);
                event(23, result);
                // Probe the terminator slot: a complete body may still have buffered bytes.
                const int limit=static_cast<int>(capacity);
                const int n = esp_http_client_read(client, response, limit);
                if (n >= 0 && n < limit && !memchr(response, 0, static_cast<size_t>(n)) &&
                    esp_http_client_is_complete_data_received(client)) {
                    response[n] = 0;
                    event(result >= 200 && result < 300 ? 25 : 26, result);
                } else { event(24, n); result = -1; }
            }
        }
    }
    esp_http_client_cleanup(client);
    volatile char* authBytes = auth;
    for (size_t i = 0; i != sizeof auth; ++i) authBytes[i] = 0;
    if (result < 0) response[0] = 0;
    return result;
}
#endif

// Returns HTTP status or -1. No perform() redirect/auth retry machinery.
inline int post(const char* path, const char* json, const char* secret, uint64_t utc,
                char* response, size_t capacity) {
    if (!response || !capacity) return -1;
    response[0] = 0;
    if (!path || !json || !*json || !secret || !utc || utc > 253402300799ULL ||
        clockUTC || strlen(json) > 4096 || capacity > INT32_MAX) return -1;
    if (!strcmp(path, "/v1/pairings")) {
        if (*secret) return -1;
    } else if ((strcmp(path, "/v1/pairings/status") && strcmp(path, "/v1/pairings/confirm") &&
                strcmp(path, "/v1/pairings/cancel")) || !deviceSecret(secret)) return -1;
    const time_t seconds = static_cast<time_t>(utc);
    tm now{};
    if (static_cast<uint64_t>(seconds) != utc || !gmtime_r(&seconds, &now)) return -1;

    // IDF debug logging prints entire request headers. Leave this tag muted.
    esp_log_level_set("HTTP_CLIENT", ESP_LOG_NONE);
    if (esp_log_level_get("HTTP_CLIENT") != ESP_LOG_NONE) return -1;
    esp_http_client_config_t cfg{};
    cfg.host = "staging.jetpack.bobvoorneveld.nl";
    cfg.path = path;
    cfg.method = HTTP_METHOD_POST;
    cfg.transport_type = HTTP_TRANSPORT_OVER_SSL;
    cfg.crt_bundle_attach = attach;
    cfg.disable_auto_redirect = true;
    cfg.timeout_ms = 7000;
    auto client = esp_http_client_init(&cfg);
    if (!client) return -1;
    char auth[53] = "Pairing ";
    if (*secret) memcpy(auth + 8, secret, 45);
    int result = -1;
    const int len = static_cast<int>(strlen(json));
    if (esp_http_client_set_header(client, "Content-Type", "application/json") == ESP_OK &&
        esp_http_client_set_header(client, "Cache-Control", "no-store") == ESP_OK &&
        (!*secret || esp_http_client_set_header(client, "Authorization", auth) == ESP_OK)) {
        clockUTC = &now;
        event(18);
        const auto opened = esp_http_client_open(client, len);
        clockUTC = nullptr;
        if (opened != ESP_OK) {
            event(19,opened);
            event(20,opened);
        } else {
            event(33);
            event(21);
            const int written=esp_http_client_write(client, json, len);
            if (written != len) event(22,written);
            else if (esp_http_client_fetch_headers(client) < 0) event(24);
            else {
                result = esp_http_client_get_status_code(client);
                event(23,result);
                int n = esp_http_client_read(client, response, static_cast<int>(capacity));
                if (n >= 0 && static_cast<size_t>(n) < capacity && !memchr(response, 0, n) &&
                    esp_http_client_is_complete_data_received(client)) {
                    response[n] = 0;
                    event(result>=200 && result<300?25:26,result);
                } else {
                    event(24,n);
                    result=-1;
                }
            }
        }
    }
    esp_http_client_cleanup(client);
    if (result < 0) response[0] = 0;
    return result;
}
} // namespace benchTLS
