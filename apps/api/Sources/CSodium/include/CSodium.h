#pragma once
#include <stddef.h>

// Stable libsodium C ABI, including Linux installations with only the runtime.
int sodium_init(void);
int sodium_memcmp(const void *, const void *, size_t);
int crypto_core_ed25519_is_valid_point(const unsigned char *);
int crypto_sign_verify_detached(const unsigned char *, const unsigned char *, unsigned long long,
                                const unsigned char *);
