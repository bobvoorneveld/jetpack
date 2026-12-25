#pragma once
#include <stddef.h>
// Stable libargon2 C ABI; Linux runtime packages need not ship the development headers.
#if __has_include(<argon2.h>)
#include <argon2.h>
#else
#include <stdint.h>
int argon2id_hash_encoded(uint32_t t_cost, uint32_t m_cost, uint32_t parallelism,
                          const void *pwd, size_t pwdlen, const void *salt, size_t saltlen,
                          size_t hashlen, char *encoded, size_t encodedlen);
int argon2id_verify(const char *encoded, const void *pwd, size_t pwdlen);
#endif
