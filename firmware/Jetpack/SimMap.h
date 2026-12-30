#pragma once
#include <cmath>
#include <cstdio>
#include <cstdint>
#include <cstdlib>
#include "Delta.h"

#ifdef ARDUINO
#include <esp_heap_caps.h>
#endif

// Synthetic fixture only: six 40 m legs. No pre-filled cells.
namespace simmap {
// Both map modes reuse this pixel buffer. Values select grid, visited cell,
// unvisited cell or trail; the buffer is rebuilt, never saved as visit data.
constexpr unsigned mapStorageBytes=240u*240u/2u;
enum class Placement : uint8_t { unavailable, psram, internal };

class MapStorage {
  uint8_t* data_=nullptr;
  Placement placement_=Placement::unavailable;
  unsigned psramTotal_=0;
  unsigned psramFree_=0;
public:
#ifndef ARDUINO
  MapStorage() { begin(); }
#endif
  void begin() {
    if (data_) return;
#ifdef ARDUINO
    psramTotal_=heap_caps_get_total_size(MALLOC_CAP_SPIRAM);
    psramFree_=heap_caps_get_free_size(MALLOC_CAP_SPIRAM);
    data_=static_cast<uint8_t*>(heap_caps_calloc(1,mapStorageBytes,
      MALLOC_CAP_SPIRAM|MALLOC_CAP_8BIT));
    if (data_) placement_=Placement::psram;
    else data_=static_cast<uint8_t*>(heap_caps_calloc(1,mapStorageBytes,
      MALLOC_CAP_INTERNAL|MALLOC_CAP_8BIT));
#else
    data_=static_cast<uint8_t*>(std::calloc(1,mapStorageBytes));
#endif
    if (data_ && placement_==Placement::unavailable) placement_=Placement::internal;
  }
  uint8_t* data() const { return data_; }
  bool ready() const { return data_!=nullptr; }
  Placement placement() const { return placement_; }
  unsigned psramTotal() const { return psramTotal_; }
  unsigned psramFree() const {
#ifdef ARDUINO
    return heap_caps_get_free_size(MALLOC_CAP_SPIRAM);
#else
    return psramFree_;
#endif
  }
};

inline MapStorage storage;
inline uint8_t* map=storage.data(); // Storage owns the allocation for renderer compatibility.
// Arduino registers external RAM after global constructors on some cores.
inline void begin() { storage.begin(); map=storage.data(); }

inline bool ready() { return storage.ready(); }
inline unsigned mapBytes() { return mapStorageBytes; }
inline unsigned internalBytesSaved() {
  return storage.placement()==Placement::psram ? mapStorageBytes : 0;
}
inline Placement placement() { return storage.placement(); }
inline unsigned psramTotal() { return storage.psramTotal(); }
inline unsigned psramFree() { return storage.psramFree(); }
inline const char* placementName() {
  switch (placement()) {
    case Placement::psram: return "psram";
    case Placement::internal: return "internal";
    case Placement::unavailable: return "unavailable";
  }
  return "unavailable";
}
inline void startupReport(char* output,unsigned capacity) {
  if (!capacity) return;
  std::snprintf(output,capacity,"PSRAM total=%u PSRAM free=%u placement=%s bytes=%u\n",
    psramTotal(),psramFree(),placementName(),mapBytes());
}

// Both modes run on loop() and drawRGBBitmap consumes each strip synchronously.
inline uint16_t strip[240*6];
// Even pixels occupy the low nibble. Update one index without erasing its neighbour.
inline uint8_t ink(unsigned i) {
  return ready() ? uint8_t((map[i/2]>>((i&1)*4))&15) : 0;
}
inline void paint(unsigned i,uint8_t value) {
  if (!ready()) return;
  auto& pair=map[i/2];
  unsigned shift=(i&1)*4;
  pair=uint8_t((pair & ~(15u<<shift)) | ((value&15u)<<shift));
}
struct Cell { int q,r; };
constexpr Cell neighbors[]={{0,-1},{1,-1},{1,0},{0,1},{-1,1},{-1,0}};
constexpr float cosine30=0.8660254f;
struct Scene {
  Cell cells[6]{};
  unsigned count=0;
  float fraction, dx=0, dy=0, range=100;
  bool visited(int q,int r) const {
    for (unsigned i=0;i<count;++i) if (cells[i].q==q && cells[i].r==r) return true;
    return false;
  }
  int turn;
  explicit Scene(unsigned meters,float extra,const Visits& visits) : fraction(((meters%40)+extra)/40.f) {
    // Rotate axial coordinates so the active leg always runs up the screen
    // from (-1,1) to (-1,0). Rider is the screen origin.
    turn=(meters/40+2)%6;
    for (unsigned j=0;j<6;++j) {
      if (!visits.has(j)) continue;
      auto c=neighbors[j];
      for (int i=0;i<turn;++i) c={c.q+c.r,-c.q};
      cells[count++]=c;
    }
    for (unsigned j=0;j<count;++j) for (auto n:neighbors) {
      auto c=cells[j];
      if (visited(c.q+n.q,c.r+n.r)) continue;
      // Project onto the finite exposed edge, not its infinite line.
      float nx=n.q*cosine30, ny=n.r+n.q*.5f;
      float x=(c.q+1)*cosine30+nx*.5f;
      float y=c.r-1+(c.q+1)*.5f+fraction+ny*.5f;
      float t=fmaxf(-cosine30/3,fminf(cosine30/3,x*ny-y*nx));
      x-=ny*t; y+=nx*t;
      float length=sqrtf(x*x+y*y);
      if (length<range-0.00001f) {range=length; dx=x; dy=y;}
    }
    if (range>0) {dx/=range; dy/=range;}
  }
};

// Render once into an indexed map, then sample it into rotated RGB565 strips.
template<class Display> void draw(Display& panel,const Scene& scene,uint16_t cyan,uint64_t trail,
                                  const uint8_t* labels,bool flying) {
  if (!ready()) return;
  constexpr uint16_t palette[]={0x21EA,0x136D,0x0884,0x07FF};
  constexpr int pitch=44;
  for (unsigned i=0;i<mapBytes();++i) map[i]=0;
  {
    for (int col=-4;col<=4;++col) for (int row=-5;row<=5;++row) {
      int cy=120+lroundf(pitch*(row+col*.5f+scene.fraction));
      int cx=120+lroundf(pitch*col*cosine30);
      uint8_t fill=scene.visited(col-1,row+1) ? 1 : 2;
      for (int j=cy-21;j<=cy+21;++j) {
        if (j<0 || j>=240) continue;
        int dy=std::abs(j-cy);
        int half=int((pitch-dy)*.57735027f)-1;
        for (int x=cx-half;x<=cx+half;++x)
          if (x>=0 && x<240) paint(j*240+x,fill);
      }
    }
    for (int s=0;s<48;++s) {
      // Trail bits follow the original loop, not the camera. Undo the leg
      // offset so previously ridden segments rotate with their hexes.
      if (!(trail & (1ULL<<s))) continue;
      int leg=(s/8+6-scene.turn)%6;
      auto a=neighbors[leg], b=neighbors[(leg+1)%6];
      for (int k=0;k<=6;++k) {
        float u=((s%8)+k/6.f)/8;
        float col=a.q+1+(b.q-a.q)*u, row=a.r-1+(b.r-a.r)*u;
        int x=120+lroundf(pitch*col*cosine30);
        int y=120+lroundf(pitch*(row+col*.5f+scene.fraction));
        for (int j=y-1;j<=y+1;++j) if (j>=0 && j<240)
          for (int i=x-1;i<=x+1;++i) if (i>=0 && i<240) paint(j*240+i,3);
      }
    }
  }
  // Ease the camera into each 60-degree bend over the last quarter-leg.
  float t=fmaxf(0,4*scene.fraction-3);
  float angle=t*t*(3-2*t)*1.04719755f;
  float cs=cosf(angle),sn=sinf(angle);
  float dx=cs*scene.dx+sn*scene.dy, dy=cs*scene.dy-sn*scene.dx;
  for (int top=0;top<240;top+=6) {
    for (int i=0;i<1440;++i) {
      int x=i%240-120,y=top+i/240-120,r2=x*x+y*y;
      auto& p=strip[i];
      if (r2>119*119) {p=0; continue;}
      if (r2>=113*113) p=r2<116*116 ? 0x44D4 : 0x0884;
      else {
        // Work backwards from each screen pixel to the source map. Forward
        // rotation would leave holes where rounded pixels miss a destination.
        int u=120+lroundf(cs*x-sn*y), v=120+lroundf(sn*x+cs*y);
        p=palette[ink(v*240+u)];
      }
      if (std::abs(x)<=58 && y>=-79 && y<=-58) p=0x0002;
      float along=x*dx+y*dy;
      if (along>=100 && 2*fabsf(y*dx-x*dy)<=117-along) p=cyan;
      if (labels && x>=-60 && x<60 && y>=-80 && y<80) {
        int bit=(y+80)*120+x+60;
        if (labels[bit/8] & (128>>(bit%8))) p=y<0 ? cyan : 0xFFFF;
      }
      p=delta::paint(x,y,flying,p);
    }
    panel.drawRGBBitmap(0,top,strip,240,6);
  }
}
} // namespace simmap
