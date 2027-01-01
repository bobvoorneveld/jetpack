#pragma once
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#ifndef BENCH_PAIR_TEST_ABI
#include <sodium.h>
#endif

namespace benchPair {
struct Signer {
    // Load only. Never provision a replacement on a read error.
    virtual bool publicKey(uint8_t (&key)[32]) = 0;
    // Sign only with the key matching expected, or fail without substitution.
    virtual bool sign(const uint8_t (&expected)[32], const uint8_t* message,
                      size_t size, uint8_t (&signature)[64]) = 0;
protected:
    ~Signer() = default;
};
class Client {
public:
    Client() = default;
    explicit Client(Signer& source) : signer(&source) {}
    Client(const Client&) = delete;
    Client& operator=(const Client&) = delete;
    ~Client() { clear(); sodium_memzero(sk, sizeof sk); }

    const char* path() const {
        switch (s.op) {
        case Create: return "/v1/pairings";
        case Status: return "/v1/pairings/status";
        case Confirm: return "/v1/pairings/confirm";
        case Cancel: return "/v1/pairings/cancel";
        default: return "";
        }
    }
    const char* body() const { return s.request; }
    const char* secret() const { return s.token; }
    const char* lookup() const { return s.code; }
    const char* comparison() const { return s.digits; }
    uint64_t expiry() const { return s.localDeadline; }
    void clear() { sodium_memzero(&s, sizeof s); }

    bool start(uint64_t utc) {
        if (!utc || s.last) return false;
        if (signer || !ready) {
            if (sodium_init() < 0 ||
                (signer ? !signer->publicKey(pk) : crypto_sign_keypair(pk, sk) != 0) ||
                crypto_hash_sha256(fingerprint, pk, sizeof pk) != 0) return false;
            ready = true;
        }
        char key[45];
        encode(pk, key);
        s.last = utc;
        s.op = Create;
        snprintf(s.request, sizeof s.request,
                 "{\"publicKey\":\"%s\",\"name\":\"Jetpack Bench\",\"model\":\"ESP32-S3\"}", key);
        return true;
    }
    bool poll(uint64_t utc) {
        if (!available(utc) || !*s.code) return false;
        prepare(Status);
        return true;
    }
    // Coordinator calls only for a fresh physical press on the displayed comparison.
    bool accept(uint64_t utc) {
        if (!available(utc) || !*s.digits) return false;
        static constexpr char domain[] = "jetpack:p4:physical-accept:v1";
        Byte message[sizeof domain + sizeof origin + 16 + 16 + 32 + 32 + 6 + 8];
        Byte* p = message;
        auto append = [&p](const auto& field) {
            memcpy(p, field, sizeof field);
            p += sizeof field;
        };
        append(domain); // both strings include their NUL separators
        append(origin);
        append(s.id);
        append(s.approval);
        append(fingerprint);
        append(s.nonce);
        memcpy(p, s.digits, 6);
        p += 6;
        for (int i = 7; i >= 0; --i) *p++ = Byte(s.deadline >> (8*i));
        Byte sig[64];
        const bool signedOk = signer ? signer->sign(pk, message, sizeof message, sig)
            : crypto_sign_detached(sig, nullptr, message, sizeof message, sk) == 0;
        sodium_memzero(message, sizeof message);
        sodium_memzero(s.digits, sizeof s.digits);
        if (signedOk) {
            char proof[89];
            encode(sig, proof);
            snprintf(s.request, sizeof s.request, "{\"id\":\"%s\",\"signature\":\"%s\"}", s.encoded, proof);
            sodium_memzero(proof, sizeof proof);
            s.op = Confirm;
        } else clear();
        sodium_memzero(sig, sizeof sig);
        return signedOk;
    }
    bool cancel(uint64_t utc) {
        if (!available(utc)) return false;
        sodium_memzero(s.digits, sizeof s.digits);
        sodium_memzero(s.code, sizeof s.code);
        prepare(Cancel);
        return true;
    }
    bool receive(int httpStatus, const char* json, uint64_t utc,
                 int32_t* failureDetail = nullptr, int32_t* expiryDelta = nullptr,
                 bool* expiryParsed = nullptr) {
        if (failureDetail) *failureDetail = 0;
        if (expiryDelta) *expiryDelta = 0;
        if (expiryParsed) *expiryParsed = false;
        if (s.op == Cancel) {
            bool ok = live(utc) && httpStatus == 204 && (!json || !*json);
            clear();
            return ok;
        }
        Reply reply;
        bool parsed = false;
        if (s.op == Create && httpStatus == 201) {
            int32_t failure = 0;
            if (!live(utc)) failure = 1; // clock
            else if (!(parsed = reply.parse(json))) failure = 2; // schema
            else {
                if (expiryParsed) *expiryParsed = reply.deadline != 0;
                failure = issued(reply, utc);
                if (failure && reply.deadline && expiryDelta) *expiryDelta = clampedDelta(reply.deadline, utc);
            }
            if (failure) {
                if (failureDetail) *failureDetail = failure;
                clear();
                return false;
            }
        }
        if (s.op == Confirm) {
            bool ok = live(utc) && httpStatus == 200 && reply.parse(json) && reply.fields == 1 &&
                      !strcmp(reply.state, "confirmed");
            clear(); // confirmation is not enrollment; only the approving user can finish
            return ok;
        }
        if (!live(utc) || (!parsed && !reply.parse(json)) ||
            !((s.op == Create && httpStatus == 201 && parsed) ||
              (s.op == Status && httpStatus == 200 && status(reply)))) {
            clear();
            return false;
        }
        s.last = utc;
        sodium_memzero(s.request, sizeof s.request);
        s.op = None;
        return true;
    }

private:
    using Byte = unsigned char;
    Signer* const signer = nullptr; // Borrowed for the client lifetime; null only for RAM bench.
    Byte sk[64]{}, pk[32]{}, fingerprint[32]{};
    bool ready = false;
    template<size_t N, size_t M>
    static void encode(const Byte (&bytes)[N], char (&text)[M]) {
        static_assert(M == 4 * ((N + 2) / 3) + 1);
        sodium_bin2base64(text, M, bytes, N, sodium_base64_VARIANT_ORIGINAL);
    }
    template<size_t N>
    static bool decode(const char* text, Byte (&bytes)[N]) {
        char canonical[4 * ((N + 2) / 3) + 1];
        size_t n = 0;
        bool ok = strlen(text) == sizeof canonical - 1 &&
            !sodium_base642bin(bytes, N, text, strlen(text), nullptr, &n, nullptr, sodium_base64_VARIANT_ORIGINAL) && n == N;
        if (ok) {
            encode(bytes, canonical);
            ok = !strcmp(text, canonical);
        }
        sodium_memzero(canonical, sizeof canonical);
        return ok;
    }

    static bool numeric(const char* text, size_t n) {
        return strlen(text) == n && strspn(text, "0123456789") == n;
    }

    static int32_t clampedDelta(uint64_t expires, uint64_t utc) {
        constexpr uint64_t limit = 86400;
        if (expires >= utc) {
            const uint64_t delta = expires - utc;
            return static_cast<int32_t>(delta > limit ? limit : delta);
        }
        const uint64_t delta = utc - expires;
        return -static_cast<int32_t>(delta > limit ? limit : delta);
    }

    // Flat P4 ASCII subset. Foundation may escape '/' in Base64 and URLs.
    struct Reply {
        char id[25]{}, token[45]{}, code[9]{}, fp[45]{}, state[16]{}, digits[7]{},
             approval[25]{}, nonce[45]{}, audience[48]{};
        uint64_t deadline = 0;
        unsigned fields = 0;
        const char* p = nullptr;
        ~Reply() { sodium_memzero(token, sizeof token); }

        void whitespace() { while (*p && strchr(" \r\n\t", *p)) ++p; }
        bool take(char ch) {
            whitespace();
            if (*p != ch) return false;
            ++p;
            return true;
        }
        bool text(char* out, size_t capacity) {
            if (!take('"')) return false;
            while (*p != '"') {
                if (*p < ' ' || *p > '~' || capacity <= 1) return false;
                if (*p == '\\' && *++p != '/') return false;
                *out++ = *p++;
                --capacity;
            }
            *out = 0;
            ++p;
            return true;
        }
        bool parse(const char* json) {
            if (!json) return false;
            for (size_t i = 0; json[i]; ++i) if (i >= 768) return false;
            p = json;
            if (!take('{')) return false;
            struct Field { const char* key; char* dest; size_t capacity; };
            const Field schema[] = {
                {"id", id, sizeof id}, {"deviceSecret", token, sizeof token}, {"code", code, sizeof code},
                {"fingerprint", fp, sizeof fp}, {"state", state, sizeof state}, {"comparison", digits, sizeof digits},
                {"approvalId", approval, sizeof approval}, {"nonce", nonce, sizeof nonce}, {"audience", audience, sizeof audience}
            };
            do {
                char key[16];
                if (!text(key, sizeof key) || !take(':')) return false;
                if (!strcmp(key, "expiresAt")) {
                    whitespace();
                    if (deadline || *p < '1' || *p > '9') return false;
                    do {
                        unsigned digit = *p++ - '0';
                        if (deadline > (UINT64_MAX - digit) / 10) return false;
                        deadline = deadline * 10 + digit;
                    } while (*p >= '0' && *p <= '9');
                } else {
                    const Field* match = nullptr;
                    for (auto& f : schema) if (!strcmp(f.key, key)) match = &f;
                    if (!match || *match->dest || !text(match->dest, match->capacity) || !*match->dest) return false;
                }
                ++fields;
            } while (take(','));
            return take('}') && take('\0');
        }
    };

    static constexpr char origin[] = "https://staging.jetpack.bobvoorneveld.nl";
    enum Operation { None, Create, Status, Confirm, Cancel };
    struct Session {
        Operation op;
        Byte approval[16], nonce[32];
        Byte id[16];
        char encoded[25];
        char request[160], token[45], code[9], digits[7];
        uint64_t deadline, localDeadline, last;
    } s{};

    bool live(uint64_t utc) const {
        return s.last && utc >= s.last && (!s.localDeadline || utc < s.localDeadline);
    }
    bool available(uint64_t utc) {
        if (!live(utc)) { clear(); return false; }
        s.last = utc;
        return s.op == None;
    }
    void prepare(Operation op) {
        s.op = op;
        snprintf(s.request, sizeof s.request, "{\"id\":\"%s\"}", s.encoded);
    }
    bool status(const Reply& r) {
        if (r.deadline != s.deadline) return false;
        if (!strcmp(r.state, "pending")) return r.fields == 2;
        if (r.fields != 6 || strcmp(r.state, "approved") || strcmp(r.audience, origin) ||
            !numeric(r.digits, 6) || !decode(r.approval, s.approval) || !decode(r.nonce, s.nonce)) return false;
        sodium_memzero(s.code, sizeof s.code);
        strcpy(s.digits, r.digits);
        return true;
    }
    int32_t issued(const Reply& r, uint64_t utc) {
        constexpr uint64_t lifetime = 300, clockTolerance = 5;
        Byte secretBytes[32];
        char expected[45];
        encode(fingerprint, expected);
        int32_t failure = 0;
        if (r.fields != 5 || !r.deadline) failure = 2; // schema
        else if (r.deadline <= utc || utc - s.last >= lifetime) failure = 3; // expired
        else if (r.deadline - utc > lifetime + clockTolerance) failure = 4; // too far
        else if (!numeric(r.code, 8)) failure = 5; // code
        else if (strcmp(r.fp, expected)) failure = 6; // fingerprint
        else if (!decode(r.id, s.id)) failure = 7; // id
        else if (!decode(r.token, secretBytes)) failure = 8; // secret
        sodium_memzero(secretBytes, sizeof secretBytes);
        if (failure) return failure;
        strcpy(s.encoded, r.id);
        strcpy(s.token, r.token);
        strcpy(s.code, r.code);
        s.deadline = r.deadline; // Exact server value for status and signed confirmation.
        // During Create, last is still the start time; live() ruled out clock rollback.
        s.localDeadline = r.deadline - s.last > lifetime ? s.last + lifetime : r.deadline;
        return 0;
    }
};
} // namespace benchPair
