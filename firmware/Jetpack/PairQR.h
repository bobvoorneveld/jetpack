#pragma once
#ifdef ARDUINO
#include <qrcode.h>
#endif
inline void drawPairQR(const char* name,const char* proof) {
  char payload[21];
  snprintf(payload,sizeof payload,"JP:%.4s:%.12s",name+7,proof);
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
