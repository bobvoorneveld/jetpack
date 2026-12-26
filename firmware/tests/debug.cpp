#include "BenchHarness.h"
#include "../Jetpack/Jetpack.ino"
#include <cassert>
#include "../Jetpack/RadioBuffers.h"
int main() {
  // ESP32-S3 Arduino 4.0.0 IDF defaults before the Arduino WiFi policy.
  struct Buffers {
    int static_tx_buf_num=8, dynamic_tx_buf_num=0, tx_buf_type=0;
    int cache_tx_buf_num=16, static_rx_buf_num=8, dynamic_rx_buf_num=32;
  } wifi;
  debugBLE::prepareBuffers(wifi);
  assert(wifi.static_tx_buf_num==0 && wifi.tx_buf_type==1 && wifi.dynamic_tx_buf_num==32);
  assert(wifi.cache_tx_buf_num==4 && wifi.static_rx_buf_num==4 && wifi.dynamic_rx_buf_num==32);
  setup();
  assert(bench.remote("sim",3,100) && bench.mode==MissionBench::running);
  assert(bench.remote("pause",5,200) && bench.mode==MissionBench::paused);
  assert(!bench.remote("reset",5,300) && !bench.remote("sim\0x",5,300));
  assert(!bench.remote("ride",4,300));
  replay::loading=true;
  assert(!bench.remote("gps",3,300));
  replay::loading=false;
  bench.length=1;
  assert(!bench.remote("resume",6,300));
  bench.length=0;
  assert(bench.remote("resume",6,300) && bench.mode==MissionBench::running);
  assert(bench.remote("stop",4,400) && bench.mode==MissionBench::ended);
  assert(bench.remote("gps",3,500) && bench.mode==MissionBench::live);
}
