#pragma once
namespace debugBLE {
// Match Arduino 4.0.0 WiFiGeneric's dynamic profile when calling IDF directly.
// Don't reserve the full TX pool before NimBLE gets its transport buffers.
template<class Config> inline void prepareBuffers(Config& wifi) {
  wifi.static_tx_buf_num=0;
  wifi.dynamic_tx_buf_num=32;
  wifi.tx_buf_type=1;
  wifi.cache_tx_buf_num=4; // Must stay nonzero.
  wifi.static_rx_buf_num=4;
  wifi.dynamic_rx_buf_num=32;
}
}
