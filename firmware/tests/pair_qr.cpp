#include <cassert>
#include <cstdio>
#include <cstring>
using esp_qrcode_handle_t = int;
constexpr int ESP_QRCODE_ECC_MED=1;
struct esp_qrcode_config_t { void (*display_func)(int); int max_qrcode_version, qrcode_ecc_level; };
int esp_qrcode_get_size(int size) {return size;}
bool esp_qrcode_get_module(int, int x,int y) {return x==1 && y==2;}
int size=25, calls=0;
void esp_qrcode_generate(esp_qrcode_config_t* c,const char* data) {
  assert(!strcmp(data,"JP:09AF:ABCDEFGH"));
  assert(strlen(data)==16);
  assert(c->max_qrcode_version==2 && c->qrcode_ecc_level==ESP_QRCODE_ECC_MED);
  c->display_func(size);
}
struct Panel {
  void fillRect(int x,int y,int w,int h,int color) {
    int origin=120-size*5/2;
    if (!calls++) assert(color==65535 && x==origin-20 && y==x && w==(size+8)*5 && h==w && 2*(120-x)*(120-x)<120*120);
    else assert(color==0 && x==origin+5 && y==origin+10 && w==5 && h==5);
  }
} screenTFT;
#include "../Jetpack/PairQR.h"
int main() {
  char payload[17]{};
  assert(makePairQRPayload(payload,sizeof payload,"09AF","ABCDEFGH"));
  assert(!strcmp(payload,"JP:09AF:ABCDEFGH"));
  assert(strlen(payload)==16);
  assert(!makePairQRPayload(payload,sizeof payload,"09AF","ABCDEFGH2345"));
  assert(!makePairQRPayload(payload,sizeof payload,"09AG","ABCDEFGH"));
  for(size=21;size<=29;size+=4) {
    calls=0;
    drawPairQR("PROV_JP09AF","ABCDEFGH");
    if(calls!=(size<=25?2:0)) return puts("FAIL: missing or oversized pairing QR"),1;
  }
}
