struct SerialStub { void print(const char*) {} };
SerialStub Serial;
#include "../Jetpack/Replay.h"
#include "../Jetpack/BleMailbox.h"
#include <cassert>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <string>

static uint32_t crc32(const uint8_t* data, unsigned size) {
  uint32_t sum=~0u;
  for (unsigned i=0;i<size;++i) {
    sum^=data[i];
    for (int bit=0;bit<8;++bit) sum=(sum>>1)^((sum&1)?0xedb88320u:0u);
  }
  return ~sum;
}

static std::string hex(const uint8_t* data, unsigned size) {
  std::string out;
  constexpr char digits[]="0123456789abcdef";
  for (unsigned i=0;i<size;++i) {
    out+=digits[data[i]>>4]; out+=digits[data[i]&15];
  }
  return out;
}

static std::string request(const std::string& line) {
  char reply[32]{};
  assert(bleMailbox::receive(reinterpret_cast<const uint8_t*>(line.data()),line.size(),reply,sizeof reply));
  return reply;
}

int main() {
  replay::Point points[]={{0,0,0,0,100},{1000,1,0,10000000u,100}};
  replay::Cell cells[]={{0,0,0},{0,0,0}};
  uint8_t data[sizeof points+sizeof cells];
  std::memcpy(data,points,sizeof points);
  std::memcpy(data+sizeof points,cells,sizeof cells);
  char begin[64];
  std::snprintf(begin,sizeof begin,"b:2:1:1:%08x",crc32(data,sizeof data));

  assert(request(begin)=="QUEUED");
  assert(request("?")=="WAIT");
  bleMailbox::loop(100);
  assert(request("?")=="OK:0");
  unsigned offset=0;
  while (offset<sizeof data) {
    unsigned size=sizeof data-offset>64?64:sizeof data-offset;
    char line[160];
    std::snprintf(line,sizeof line,"d:%u:%s",offset,hex(data+offset,size).c_str());
    assert(request(line)=="QUEUED");
    assert(request("?")=="WAIT");
    bleMailbox::loop(101+offset);
    offset+=size;
    char expected[32]; std::snprintf(expected,sizeof expected,"OK:%u",offset);
    assert(request("?")==expected);
  }
  assert(request("e")=="QUEUED");
  bleMailbox::loop(500);
  assert(request("?")==std::string("OK:")+std::to_string(sizeof data));
  assert(replay::loaded && !replay::active);

  assert(request(begin)=="QUEUED");
  bleMailbox::loop(600);
  assert(request("x")=="QUEUED");
  bleMailbox::loop(601);
  assert(request("?")=="OK:0");
  assert(!replay::loaded && !replay::loading);

  assert(request(begin)=="QUEUED");
  bleMailbox::loop(700);
  assert(request("d:0:00")=="QUEUED");
  bleMailbox::loop(701);
  assert(request("?")=="OK:1");
  bleMailbox::loop(30701);
  assert(!replay::loaded && !replay::loading);

  replay::active=true; replay::state=replay::running;
  replay::loaded=true;
  replay::count=2; replay::sparks=1; replay::sectors=1; replay::crc=0x12345678;
  assert(request(begin)=="QUEUED");
  bleMailbox::loop(40000);
  assert(request("?")=="ERR");
  assert(replay::active && replay::loaded && replay::count==2 && replay::crc==0x12345678);
  assert(request("x")=="QUEUED");
  bleMailbox::loop(40001);
  assert(request("?")=="ERR");
  assert(replay::active && replay::loaded && replay::count==2 && replay::crc==0x12345678);
  replay::active=false;

  assert(request("b:2:1:1:00000000")=="QUEUED");
  bleMailbox::loop(50000);
  assert(request("e")=="QUEUED");
  bleMailbox::loop(50001);
  assert(request("?")=="ERR");
  assert(!replay::loaded && !replay::loading);

  assert(request("b:2:1:1:00000000")=="QUEUED");
  bleMailbox::loop(55000);
  assert(request("d:0:gg")=="QUEUED");
  bleMailbox::loop(55001);
  assert(request("e")=="QUEUED");
  bleMailbox::loop(55002);
  assert(request("?")=="ERR");
  assert(!replay::loaded && !replay::loading);

  assert(request("b:2:1:1:00000000")=="QUEUED");
  bleMailbox::loop(60000);
  assert(replay::loading);
  replay::uploadTick(89999);
  assert(replay::loading);
  replay::uploadTick(90000);
  assert(!replay::loading && replay::uploadError);
  assert(request("?")=="ERR");

  char load[]="load 2 1 1 00000000";
  assert(replay::command(load,0));
  assert(replay::uploadOwner==replay::UploadOwner::usb && replay::loading);
  assert(replay::command(":00",0));
  unsigned receivedBeforeRejectedLoad=replay::received;
  assert(replay::command(load,0));
  assert(replay::uploadOwner==replay::UploadOwner::usb && replay::loading && replay::received==receivedBeforeRejectedLoad);
  assert(!replay::uploadCommand("b:2:1:1:00000000",16,0));
  assert(replay::uploadOwner==replay::UploadOwner::usb && replay::loading && replay::received==receivedBeforeRejectedLoad);
  assert(replay::command("finish",0));
  assert(replay::uploadOwner==replay::UploadOwner::none && !replay::loading && replay::uploadError);
  replay::state=replay::ended; replay::count=0;
  assert(std::string(replay::status())=="END");

  assert(replay::command(load,1000));
  assert(replay::uploadOwner==replay::UploadOwner::usb && replay::loading);
  replay::uploadTick(30999);
  assert(replay::uploadOwner==replay::UploadOwner::usb && replay::loading);
  assert(replay::command(":00",2000));
  replay::uploadTick(31999);
  assert(replay::uploadOwner==replay::UploadOwner::usb && replay::loading);
  replay::uploadTick(32000);
  assert(replay::uploadOwner==replay::UploadOwner::none && !replay::loading && replay::uploadError);

  assert(replay::command(load,40000));
  assert(replay::uploadOwner==replay::UploadOwner::usb && replay::loading);
  assert(request("e")=="QUEUED");
  bleMailbox::loop(40001);
  assert(replay::uploadOwner==replay::UploadOwner::usb && replay::loading);
  assert(request("x")=="QUEUED");
  bleMailbox::loop(40002);
  assert(replay::uploadOwner==replay::UploadOwner::usb && replay::loading);
  assert(!replay::uploadCommand("e",1,40001));
  assert(replay::uploadOwner==replay::UploadOwner::usb && replay::loading);

  assert(replay::clear());
  assert(replay::uploadOwner==replay::UploadOwner::none && !replay::loading);

  assert(replay::command(load,50000));
  assert(replay::command(":gg",50001));
  assert(replay::uploadOwner==replay::UploadOwner::none && !replay::loading);
  assert(replay::command(load,50002));
  assert(replay::uploadOwner==replay::UploadOwner::usb && replay::loading);

  assert(replay::clear());
  replay::uploadError=false;
  char usbLoad[64];
  std::snprintf(usbLoad,sizeof usbLoad,"load 2 1 1 %08x",crc32(data,sizeof data));
  assert(request(begin)=="QUEUED");
  assert(replay::command(usbLoad,60000));
  bleMailbox::loop(60001);
  assert(replay::uploadOwner==replay::UploadOwner::usb && replay::loading);
  assert(!replay::uploadError);
  assert(request("?")=="ERR");
  std::string usbChunk=":"+hex(data,sizeof data);
  assert(replay::command(usbChunk.c_str(),60002));
  assert(replay::command("finish",60003));
  assert(replay::loaded && !replay::uploadError);

  assert(replay::clear());
  replay::uploadError=false;
  assert(request("d:0:00")=="QUEUED");
  assert(replay::command(usbLoad,61000));
  bleMailbox::loop(61001);
  assert(replay::uploadOwner==replay::UploadOwner::usb && replay::loading);
  assert(!replay::uploadError);
  assert(request("?")=="ERR");
  assert(replay::command(usbChunk.c_str(),61002));
  assert(replay::command("finish",61003));
  assert(replay::loaded && !replay::uploadError);

  assert(replay::clear());
  replay::uploadError=false;
  assert(request(begin)=="QUEUED");
  bleMailbox::loop(62000);
  assert(replay::loading && replay::uploadOwner==replay::UploadOwner::ble);
  assert(request("d:0:gg")=="QUEUED");
  bleMailbox::loop(62001);
  assert(!replay::loading && replay::uploadOwner==replay::UploadOwner::none);
  assert(!replay::loaded && request("?")=="ERR");
  replay::active=false;
  replay::command("ride",62002);
  assert(!replay::active);
  assert(request(begin)=="QUEUED");
  bleMailbox::loop(62003);
  assert(replay::loading && replay::uploadOwner==replay::UploadOwner::ble);
  assert(request("?")=="OK:0");
  return 0;
}
