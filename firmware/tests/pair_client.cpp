#include <cassert>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <cstdio>

using Byte = unsigned char;
#define BENCH_PAIR_TEST_ABI
constexpr int sodium_base64_VARIANT_ORIGINAL = 1;
void sodium_memzero(void*, size_t);
int sodium_init();
int crypto_sign_keypair(Byte*, Byte*);
int crypto_hash_sha256(Byte*, const Byte*, size_t);
int crypto_sign_detached(Byte*, unsigned long long*, const Byte*, unsigned long long, const Byte*);
int sodium_bin2base64(char*, size_t, const Byte*, size_t, int);
int sodium_base642bin(Byte*, size_t, const char*, size_t, const char*, size_t*, const char**, int);
#include "../Jetpack/BenchPairClient.h"

void sodium_memzero(void* value, size_t size) { std::memset(value, 0, size); }
int sodium_init() { return 0; }
int crypto_sign_detached(Byte* signature, unsigned long long*, const Byte*, unsigned long long,
                         const Byte*) {
  std::memset(signature, 0x33, 64);
  return 0;
}
int crypto_sign_keypair(Byte* publicKey, Byte* secretKey) {
  std::memset(publicKey, 0x11, 32);
  std::memset(secretKey, 0x22, 64);
  return 0;
}
int crypto_hash_sha256(Byte* output, const Byte*, size_t) {
  std::memset(output, 0x11, 32);
  return 0;
}

static constexpr char alphabet[] =
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

int sodium_bin2base64(char* output, size_t, const Byte* input, size_t length, int) {
  size_t written = 0;
  for (size_t i = 0; i < length; i += 3) {
    const unsigned value = unsigned(input[i]) << 16 |
        (i + 1 < length ? unsigned(input[i + 1]) << 8 : 0) |
        (i + 2 < length ? unsigned(input[i + 2]) : 0);
    output[written++] = alphabet[(value >> 18) & 63];
    output[written++] = alphabet[(value >> 12) & 63];
    output[written++] = i + 1 < length ? alphabet[(value >> 6) & 63] : '=';
    output[written++] = i + 2 < length ? alphabet[value & 63] : '=';
  }
  output[written] = 0;
  return 0;
}

int sodium_base642bin(Byte* output, size_t capacity, const char* input, size_t length,
                      const char*, size_t* written, const char**, int) {
  if (length && (length < 4 || length / 4 * 3 - (input[length-1]=='=') - (input[length-2]=='=') > capacity)) return -1;
  if (length % 4) return -1;
  size_t out = 0;
  for (size_t i = 0; i < length; i += 4) {
    unsigned value = 0;
    for (size_t j = 0; j < 4; ++j) {
      if (input[i + j] == '=') value <<= 6;
      else {
        const char* found = std::strchr(alphabet, input[i + j]);
        if (!found) return -1;
        value = (value << 6) | unsigned(found - alphabet);
      }
    }
    output[out++] = Byte(value >> 16);
    if (input[i + 2] != '=') output[out++] = Byte(value >> 8);
    if (input[i + 3] != '=') output[out++] = Byte(value);
  }
  *written = out;
  return 0;
}

static const char* fingerprint() { return "ERERERERERERERERERERERERERERERERERERERERERE="; }
static const char* id() { return "AAAAAAAAAAAAAAAAAAAAAA=="; }
static const char* secret() { return "AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE="; }

static void begin(benchPair::Client& client, uint64_t utc) {
  client.clear();
  assert(client.start(utc));
}

static void reply(char* output, const char* expiry, const char* code = "12345678",
                  const char* fp = fingerprint(), const char* deviceID = id(),
                  const char* deviceSecret = secret()) {
  snprintf(output, 512,
      "{\"id\":\"%s\",\"deviceSecret\":\"%s\",\"code\":\"%s\","
      "\"fingerprint\":\"%s\",\"expiresAt\":%s}",
      deviceID, deviceSecret, code, fp, expiry);
}

struct Slot final : benchPair::Signer {
  Byte tag = 2;
  bool publicKey(Byte (&out)[32]) override {
    if (!tag) return false;
    memset(out, tag, sizeof out);
    return true;
  }
  bool sign(const Byte (&expected)[32], const Byte*, size_t, Byte (&sig)[64]) override {
    Byte current[32];
    if (!publicKey(current) || memcmp(current, expected, sizeof current)) return false;
    memset(sig, 0x55, sizeof sig);
    return true;
  }
};

static void continuity() {
  Slot slot;
  constexpr uint64_t now = 1800000000;
  char json[512];
  char encodedKey[45];
  Byte expected[32];
  memset(expected, 2, sizeof expected);
  sodium_bin2base64(encodedKey, sizeof encodedKey, expected, sizeof expected, sodium_base64_VARIANT_ORIGINAL);
  for (int i = 0; i < 10; ++i) {
    benchPair::Client c(slot);
    slot.tag = 0;
    assert(!c.start(now) && !*c.body());
    slot.tag = 2;
    assert(c.start(now));
    assert(strstr(c.body(), encodedKey));
    assert(!*c.secret() && !*c.comparison());
    reply(json, "1800000300");
    assert(c.receive(201, json, now) && c.poll(now+1));
    snprintf(json, sizeof json, R"({"state":"approved","expiresAt":1800000300,"approvalId":"%s","nonce":"%s","comparison":"123456","audience":"https://staging.jetpack.bobvoorneveld.nl"})", id(), fingerprint());
    assert(c.receive(200, json, now+1));
    if (i == 9) slot.tag = 3;
    assert(c.accept(now + 2) == (i != 9));
    if (i == 9) assert(!*c.body() && !*c.secret());
    else assert(strstr(c.body(), "VVVVVVVV"));
    c.clear();
    slot.tag = 0;
    assert(!c.start(now + 3) && !*c.body());
  }
}

int main() {
  continuity();
  constexpr uint64_t now = 1800000000;
  char json[512];
  int32_t reason = 0;
  int32_t skew = 0;
  benchPair::Client client;

  begin(client, now);
  reply(json, "1800000300");
  assert(client.receive(201, json, now, &reason, &skew));
  assert(reason == 0 && skew == 0);

  begin(client, now);
  reply(json, "1800000300");
  assert(!client.receive(201, json, now - 1, &reason, &skew));
  assert(reason == 1 && skew == 0);

  begin(client, now);
  reply(json, "1800000301");
  assert(client.receive(201, json, now, &reason, &skew));
  assert(reason == 0 && skew == 0 && client.expiry() == now + 300);
  assert(client.poll(now + 299));
  assert(client.receive(200, R"({"state":"pending","expiresAt":1800000301})", now + 299));
  assert(!client.poll(now + 300));

  begin(client, now);
  reply(json, "1800000310");
  assert(client.receive(201, json, now + 10));
  assert(client.expiry() == now + 300 && !client.poll(now + 300));
  begin(client, now);
  reply(json, "1800000600");
  assert(!client.receive(201, json, now + 300, &reason, &skew) && reason == 3);

  begin(client, now);
  reply(json, "1800000305");
  assert(client.receive(201, json, now) && client.expiry() == now + 300);
  assert(client.poll(now + 1));
  assert(!client.receive(200, R"({"state":"pending","expiresAt":1800000300})", now + 1));

  begin(client, now);
  reply(json, "1800000299");
  assert(client.receive(201, json, now) && client.expiry() == now + 299);
  begin(client, now);
  reply(json, "1800000301", "12345678", "invalid");
  assert(!client.receive(201, json, now, &reason, &skew) && reason == 6 && skew == 301);
  begin(client, now);
  reply(json, "1800000000");
  assert(!client.receive(201, json, now, &reason, &skew) && reason == 3 && skew == 0);
  begin(client, now);
  reply(json, "1800000306");
  assert(!client.receive(201, json, now, &reason, &skew));
  assert(reason == 4 && skew == 306);

  begin(client, now);
  reply(json, "1800100000");
  assert(!client.receive(201, json, now, &reason, &skew));
  assert(reason == 4 && skew == 86400);

  begin(client, now);
  reply(json, "1799999999");
  assert(!client.receive(201, json, now, &reason, &skew));
  assert(reason == 3 && skew == -1);

  begin(client, now);
  reply(json, "184467440737095516160");
  assert(!client.receive(201, json, now, &reason, &skew));
  assert(reason == 2 && skew == 0);

  bool hasDeadline=true;
  begin(client, now);
  assert(!client.receive(201, "{\"state\":\"pending\"}", now, &reason, &skew, &hasDeadline));
  assert(reason==2 && !hasDeadline && skew==0);

  begin(client, now);
  assert(!client.receive(201, "{bad", now, &reason, &skew));
  assert(reason == 2 && skew == 0);

  begin(client, now);
  reply(json, "1800000300", "1234567");
  assert(!client.receive(201, json, now, &reason, &skew) && reason == 5);
  begin(client, now);
  reply(json, "1800000300", "12345678", "wrong");
  assert(!client.receive(201, json, now, &reason, &skew) && reason == 6);
  begin(client, now);
  reply(json, "1800000300", "12345678", fingerprint(), "wrong");
  assert(!client.receive(201, json, now, &reason, &skew) && reason == 7);
  begin(client, now);
  reply(json, "1800000300", "12345678", fingerprint(), id(), "wrong");
  assert(!client.receive(201, json, now, &reason, &skew) && reason == 8);
}
