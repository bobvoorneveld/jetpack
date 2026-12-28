#pragma once
#include <cstddef>
#include <cstdio>
#include <cstring>
#ifdef ARDUINO
#include <qrcode.h>
#endif
constexpr std::size_t pairQrPayloadLength=16;

inline bool makePairQRPayload(char* out,std::size_t capacity,const char* serial,const char* proof) {
  if (!out || !serial || !proof || capacity<=pairQrPayloadLength) return false;
  if (std::strlen(serial)!=4 || std::strlen(proof)!=8) return false;
  for (std::size_t i=0;i<4;++i)
    if (!((serial[i]>='0' && serial[i]<='9') || (serial[i]>='A' && serial[i]<='F'))) return false;
  for (std::size_t i=0;i<8;++i)
    if (proof[i]<'A' || proof[i]>'Z') return false;
  int written=std::snprintf(out,capacity,"JP:%.4s:%.8s",serial,proof);
  return written==static_cast<int>(pairQrPayloadLength) && std::strlen(out)==pairQrPayloadLength;
}

inline void drawPairQR(const char* name,const char* proof) {
  char payload[pairQrPayloadLength+1]{};
  if (!name || std::strlen(name)<7 || !makePairQRPayload(payload,sizeof payload,name+7,proof)) return;
  esp_qrcode_config_t cfg{};
  cfg.max_qrcode_version=2;
  cfg.qrcode_ecc_level=ESP_QRCODE_ECC_MED;
  cfg.display_func=[](esp_qrcode_handle_t qr) {
    const int n=esp_qrcode_get_size(qr);
    if(n!=21 && n!=25) return;
    const int origin=120-n*5/2;
    screenTFT.fillRect(origin-20,origin-20,(n+8)*5,(n+8)*5,0xffff);
    for(int y=0;y<n;++y) for(int x=0;x<n;++x)
      if(esp_qrcode_get_module(qr,x,y)) screenTFT.fillRect(origin+x*5,origin+y*5,5,5,0);
  };
  esp_qrcode_generate(&cfg,payload);
}
