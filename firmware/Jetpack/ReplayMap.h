#pragma once
#include "Replay.h"
#include "SimMap.h"
#ifdef ARDUINO
#include <Adafruit_GFX.h>
#endif

namespace replay {
// North stays up. Axial hex coordinates (q,r) become screen-aligned grid
// coordinates (q + r/2, r*h): each row shifts half a cell to the right.
// Subtract the rider position before scaling by pitch (pixels per spacing).
constexpr float h=.8660254f, pitch=76;
inline bool visited(int q,int r) {
  for (unsigned i=0;i<seen;++i) {
    auto c=cell(i);
    if (c.q==q && c.r==r) return true;
  }
  return false;
}
struct Edge {
  // Only sides facing an unvisited Spark are frontier. Find the closest
  // point on any such side: its direction drives the rim arrow and its
  // distance drives the large meter label, not the trip distance below it.
  float x=0,y=0,d=4096;
  explicit Edge(Point p) {
    for (unsigned i=0;i<seen;++i) {
      auto c=cell(i);
      float u=c.q+.5f*c.r-p.x,v=c.r*h-p.y;
      if (u*u+v*v>(d+1)*(d+1)) continue;
      for (auto n:simmap::neighbors) {
        if (visited(c.q+n.q,c.r+n.r)) continue;
        float nx=n.q+.5f*n.r,ny=n.r*h;
        // The side midpoint lies halfway toward the neighbor. Slide along
        // the perpendicular (-ny,nx), stopping at either corner if needed.
        float t=fmaxf(-h/3,fminf(h/3,u*ny-v*nx));
        float a=u+nx*.5f-ny*t,b=v+ny*.5f+nx*t;
        float len=sqrtf(a*a+b*b);
        if (len<d) {d=len; x=a; y=b;}
      }
    }
    if (d>0) {x/=d; y/=d;}
  }
};
inline void raster(Point p) {
  auto& pixels=simmap::map;
  std::memset(pixels,0,sizeof pixels);
  int row=lroundf(p.y/h);
  for (int r=row-4;r<=row+4;++r) {
    int col=lroundf(p.x-.5f*r);
    for (int q=col-3;q<=col+3;++q) {
      int cx=120+lroundf(pitch*(q+.5f*r-p.x)), cy=120+lroundf(pitch*(r*h-p.y));
      int fill=visited(q,r)?1:2;
      for (int dy=-44;dy<=44;++dy) {
        if (cy+dy<0 || cy+dy>=240) continue;
        int half=int(fminf(pitch/2,pitch-2*h*abs(dy)))-1;
        for (int x=cx-half;x<=cx+half;++x)
          if (x>=0 && x<240) pixels[(cy+dy)*240+x]=fill;
      }
    }
  }
  for (unsigned i=0;i<=index;++i) {
    // End the trail at the interpolated rider, not the next recorded point.
    auto a=point(i),b=i==index?p:point(i+1);
    if (i!=index && b.gap()) continue;
    if (fabsf(a.x-p.x)>4 || fabsf(a.y-p.y)>4) continue;
    int steps=1+int(pitch*fmaxf(fabsf(b.x-a.x),fabsf(b.y-a.y)));
    for (int j=0;j<=steps;++j) {
      float f=float(j)/steps;
      int x=120+lroundf(pitch*(a.x-p.x+f*(b.x-a.x)));
      int y=120+lroundf(pitch*(a.y-p.y+f*(b.y-a.y)));
      for (int v=y-1;v<=y+1;++v) for (int u=x-1;u<=x+1;++u)
        if (v>=0 && v<240 && u>=0 && u<240) pixels[v*240+u]=3;
    }
  }
}
template<class Display> void draw(Display& panel,uint32_t now) {
  // Throttle normal motion, but show state changes immediately (dirty).
  // The route clock runs independently in advance(), even on skipped frames.
  if (!dirty && (state!=running || uint32_t(now-painted)<250)) return;
  dirty=false; painted=now;
  float speed; Point p=current(speed); Edge edge(p);
  raster(p);
  // Printing after the map leaves a visible blank interval on every refresh.
  // Reuse one 1-bit line (8 rows at size 3) and stamp only the glyphs onto
  // the indexed map before sending any strips. The background stays visible.
  static GFXcanvas1 mask(240,24);
  auto labels=[&](auto& target,bool stencil) {
    auto label=[&](int y,int size,const char* s) {
      if (stencil) mask.fillScreen(0);
      target.setTextColor(stencil?1:0xffff);
      target.setTextSize(size);
      target.setCursor(120-3*size*int(std::strlen(s)),stencil?0:y);
      target.print(s);
      if (!stencil) return;
      const auto* bits=mask.getBuffer();
      for (int i=0;i<240*8*size;++i)
        if (bits[i/8] & (0x80>>(i%8))) simmap::map[y*240+i]=4;
    };
    char text[48];
    std::snprintf(text,sizeof text,"RIDE %s",status()); label(34,2,text);
    std::snprintf(text,sizeof text,"%.1f KM/H",double(speed)); label(55,2,text);
    std::snprintf(text,sizeof text,"%ld m",lroundf(edge.d*p.scale)); label(157,3,text);
    std::snprintf(text,sizeof text,"%.2f KM  %u SP  %u SEC",p.mm()/1e6,seen,large); label(190,1,text);
  };
  if (mask.getBuffer()) { mask.setTextWrap(false); labels(mask,true); }
  constexpr uint16_t colors[]={0x21EA,0x136D,0x0884,0x07FF,0xffff};
  static uint16_t strip[1440];
  // Expand palette indices to display colors six rows at a time so we do
  // not need a second full-screen buffer for the rim, arrow and marker.
  for (int top=0;top<240;top+=6) {
    for (int i=0;i<1440;++i) {
      int x=i%240-120,y=top+i/240-120,r=x*x+y*y;
      auto& pixel=strip[i];
      pixel=r>119*119?0:r>=113*113?0x21EA:colors[simmap::map[top*240+i]];
      float along=x*edge.x+y*edge.y;
      if (along>=100 && 2*fabsf(y*edge.x-x*edge.y)<=117-along) pixel=0x07ff;
      if (r<=36) pixel=r<=16?0xffff:0x07ff;
    }
    panel.drawRGBBitmap(0,top,strip,240,6);
  }
  if (!mask.getBuffer()) labels(panel,false); // Low-memory fallback only.
}
}
