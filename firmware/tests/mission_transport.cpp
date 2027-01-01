#include <cassert>
#include <cstdint>
#include <cstring>
#include <ctime>
#include <string>
#include <utility>
#include <vector>

// Compile the actual header against a synchronous, network-free client.
#define JETPACK_MISSION_SYNC
namespace benchTLS {
struct mbedtls_x509_time { int year, mon, day, hour, min, sec; };
struct mbedtls_x509_crt { mbedtls_x509_time valid_from, valid_to; };
struct mbedtls_ssl_config {};
using esp_err_t = int;
constexpr int MBEDTLS_ERR_X509_FATAL_ERROR=-1, ESP_OK=0, ESP_LOG_NONE=0;
constexpr int HTTP_METHOD_POST=1, HTTP_TRANSPORT_OVER_SSL=2;
int esp_crt_verify_callback(void*, mbedtls_x509_crt*, int, uint32_t*) { return 0; }
int esp_crt_bundle_attach(void*) { return 0; }
void mbedtls_ssl_conf_verify(mbedtls_ssl_config*, decltype(&esp_crt_verify_callback), void*) {}
struct esp_http_client_config_t {
    const char *host, *path;
    int method, transport_type;
    int (*crt_bundle_attach)(void*);
    bool disable_auto_redirect;
    int timeout_ms;
};
extern thread_local tm* clockUTC;
int attach(void*);
using Events = std::vector<std::pair<int,int>>;
struct Client {
    int inits=0, opens=0, writes=0, cleanups=0, opened=0, status=200;
    int socketError=0, tlsError=0, code=0, flags=0, socketReads=0, tlsReads=0;
    bool complete=true, chunked=false, rejectHeader=false, muted=false;
    std::string response="OK", sent, path;
    Events events;
} fake;
void event(int id, int detail=0) { fake.events.emplace_back(id, detail); }
void esp_log_level_set(const char* tag, int level) {
    fake.muted = !strcmp(tag,"HTTP_CLIENT") && level==ESP_LOG_NONE;
}
int esp_log_level_get(const char*) { return fake.muted ? ESP_LOG_NONE : 1; }
int esp_http_client_init(esp_http_client_config_t* cfg) {
    assert(fake.muted && cfg->method==HTTP_METHOD_POST && cfg->transport_type==HTTP_TRANSPORT_OVER_SSL);
    assert(cfg->crt_bundle_attach==attach && cfg->disable_auto_redirect && cfg->timeout_ms==7000);
    fake.path=cfg->path;
    return ++fake.inits;
}
int esp_http_client_set_header(int, const char* name, const char* value) {
    if (!strcmp(name,"Authorization")) assert(value=="Bearer "+std::string(43,'A'));
    if (!strcmp(name,"Cache-Control")) assert(!strcmp(value,"no-store"));
    return fake.rejectHeader ? -1 : 0;
}
int esp_http_client_open(int, int size) {
    assert(clockUTC && clockUTC->tm_year==123 && (size==0 || size==3));
    ++fake.opens;
    return fake.opened;
}
int esp_http_client_get_errno(int client) {
    assert(client==1 && fake.opened && !fake.cleanups && !fake.tlsReads);
    ++fake.socketReads;
    return fake.socketError;
}
int esp_http_client_get_and_clear_last_tls_error(int client, int* code, int* flags) {
    assert(client==1 && fake.opened && !fake.cleanups && fake.socketReads==1);
    ++fake.tlsReads;
    if (fake.tlsError!=-1) { *code=fake.code; *flags=fake.flags; }
    return fake.tlsError;
}
int esp_http_client_write(int, const char* data, int size) {
    assert(!clockUTC && !fake.opened);
    ++fake.writes;
    fake.sent.assign(data,size);
    return size;
}
int esp_http_client_fetch_headers(int) {
    return fake.chunked ? 0 : static_cast<int>(fake.response.size());
}
int esp_http_client_get_status_code(int) { return fake.status; }
int esp_http_client_read(int, char* out, int limit) {
    // The parser can finish buffering the body before the caller drains it.
    assert(limit>=0 && limit<=3);
    return static_cast<int>(fake.response.copy(out,limit));
}
bool esp_http_client_is_complete_data_received(int) { return fake.complete; }
void esp_http_client_cleanup(int) { assert(!clockUTC); ++fake.cleanups; }
}
#include "../Jetpack/BenchPairTLS.h"

int main() {
    using namespace benchTLS;
    const uint8_t bytes[]={1,0,2};
    const RawHeader headers[]={{"Content-Type","application/octet-stream"}};
    const char* append="/v1/missions/append";
    std::string token(43,'A');
    char out[3]{};
    auto send=[&](const char* path, size_t size=3, size_t capacity=3, uint64_t utc=1700000000) {
        out[0]='!';
        return postRaw(path,bytes,size,headers,1,token.c_str(),utc,out,capacity);
    };
    assert(send(append)==200);
    assert(fake.path==append && fake.sent==std::string("\1\0\2",3) && !strcmp(out,"OK"));
    assert(fake.opens==1 && fake.cleanups==1 && !clockUTC);
    fake={}; fake.status=409;
    assert(send("/v1/missions/finalize",0)==409 && !fake.writes && fake.cleanups==1);
    fake={};
    assert(send("/v1/pairings")==-1 && send("/v1/device/discoveries")==-1);
    const size_t oversized=size_t(INT32_MAX)+1;
    assert(send(append,oversized)==-1 && send(append,3,oversized)==-1);
    assert(send(append,3,0)==-1 && send(append,3,3,0)==-1);
    token[0]='\n';
    assert(send(append)==-1 && !fake.inits);
    token[0]='A';
    fake.rejectHeader=true;
    assert(send(append)==-1 && !fake.opens && fake.cleanups==1 && !out[0]);
    for (bool chunked : {false,true}) {
        fake={}; fake.chunked=chunked;
        assert(send(append)==200 && !strcmp(out,"OK") && fake.cleanups==1);
        for (const auto& reply : {std::string("OKextra"),std::string("OK!"),std::string("a\0",2)}) {
            fake={}; fake.chunked=chunked; fake.response=reply;
            assert(send(append)==-1 && !out[0] && fake.cleanups==1);
            assert(fake.events.back().first==24);
        }
        fake={}; fake.chunked=chunked; fake.complete=false;
        assert(send(append)==-1 && !out[0] && fake.cleanups==1);
    }
    auto failure=[&](int socketError, int tlsError, int code, int flags) {
        fake={}; fake.opened=0x7002;
        fake.socketError=socketError; fake.tlsError=tlsError;
        fake.code=code; fake.flags=flags;
        assert(send(append)==-1 && !out[0] && !clockUTC);
        assert(fake.opens==1 && !fake.writes && fake.cleanups==1);
        Events expected={{18,0},{19,0x7002},{20,0x7002},{38,socketError},{39,tlsError}};
        if (code) expected.emplace_back(40,code);
        if (flags) expected.emplace_back(41,flags);
        assert(fake.events==expected);
        assert(fake.socketReads==1 && fake.tlsReads==1);
    };
    failure(111,0x8004,-0x2700,8);
    failure(0,0,0,0);
    failure(-1,-1,0,0);
    failure(0,0x8004,-0x2700,0);
    failure(0,0x8004,0,8);
}
