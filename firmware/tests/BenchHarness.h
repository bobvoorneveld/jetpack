#pragma once
#include <cassert>
#include <cstdio>
#include <cstdint>
#include <cstring>
#include <string>
#include <vector>

struct Console {
  std::string input;
  int available() { return !input.empty(); }
  int read() { int c=input.front(); input.erase(0,1); return c; }
  unsigned long baud=0;
  std::string text;
  void begin(unsigned long b) { baud=b; }
  int room=128;
  unsigned writes=0;
  int availableForWrite() const { return room; }
  size_t write(const uint8_t* bytes,size_t n) {
    assert(n && n<=size_t(room) && n<=48);
    ++writes;
    text.append(reinterpret_cast<const char*>(bytes),n);
    return n;
  }
  void print(const char* s) { text+=s; }
  void println(int n) { text+=std::to_string(n)+"\n"; }
} Serial;
// One sentinel pixel per label, so we can inspect the actual SPI strips
// without reproducing Adafruit's font on the host.
struct GFXcanvas1 {
  uint8_t bits[168*30]{};
  int x=0;
  GFXcanvas1(int w,int h) { assert(w==240 && h==168); }
  uint8_t* getBuffer() { return bits; }
  void fillScreen(int) { std::memset(bits,0,sizeof bits); }
  void setTextColor(int) {} void setTextSize(int) {} void setTextWrap(bool) {}
  void setCursor(int left,int y) { assert(y>=0 && y<168); x=left+y*240; }
  void print(const char*) { bits[x/8]|=0x80>>(x%8); }
};
std::uint32_t clockNow=1500;
unsigned long millis() { return clockNow; }
uint32_t fakeUs=UINT32_MAX-20000;
uint32_t micros() { return fakeUs; }
struct HeapProbe { unsigned getFreeHeap() const { return 12345; } } ESP;
void delay(int) {}
int pin=-1, red=-1, green=-1, blue=-1;
void rgbLedWrite(int gpio,int r,int g,int b) { pin=gpio; red=r; green=g; blue=b; }
struct Bus { int clk=-1,data=-1; void begin(int c,int,int d,int) {clk=c;data=d;} } SPI;
struct Panel {
  static inline uint16_t frame[240][240]{};
  static inline unsigned strips=0;
  static inline uint16_t* lastStrip=nullptr;
  void drawRGBBitmap(int x,int y,uint16_t* pixels,int w,int h) {
    lastStrip=pixels;
    assert(x>=0 && y>=0 && w>0 && h>0 && x+w<=240 && y+h<=240);
    for (int row=0;row<h;++row) std::memcpy(&frame[y+row][x],pixels+row*w,w*sizeof(uint16_t));
    fakeUs+=1500;
    ++strips;
  }
  int dc,cs,rst,triangles=0,dots=0,clears=0;
  bool title=false,version=false;
  std::vector<std::string> text;
  static inline int frequency=0;
  void begin(int hz) {frequency=hz;} void fillScreen(int) {} void setTextColor(int) {}
  void setCursor(int,int) {} void setTextSize(int) {}
  void fillRect(int,int,int,int,int) { ++clears; }
  void fillTriangle(int,int,int,int,int,int,int) {++triangles;}
  void fillCircle(int,int,int,int) {++dots;}
  void print(const char* s) {text.emplace_back(s);title|=!std::strcmp(s,"JETPACK");version|=!std::strcmp(s,"v0.5.17");}
};
struct Adafruit_GC9A01A : Panel {
  Adafruit_GC9A01A(Bus*,int d,int c,int r):Panel{d,c,r,0,0,0,false,false,{}} {probe=this;}
  static inline Panel* probe=nullptr;
};
constexpr std::uint32_t SERIAL_8N1=0x800001c;
struct HardwareSerial {
  static inline HardwareSerial* probe=nullptr;
  int number,rx=-2,tx=-2;
  unsigned long baud=0;
  std::uint32_t config=0;
  std::string incoming;
  std::size_t next=0;
  explicit HardwareSerial(int n):number(n) {probe=this;}
  void begin(unsigned long b,std::uint32_t c,int r,int t) {baud=b;config=c;rx=r;tx=t;}
  int available() {return static_cast<int>(incoming.size()-next);}
  int read() {return next<incoming.size()?static_cast<unsigned char>(incoming[next++]):-1;}
};
inline bool contains(const std::string& text,const char* part) {return text.find(part)!=std::string::npos;}
