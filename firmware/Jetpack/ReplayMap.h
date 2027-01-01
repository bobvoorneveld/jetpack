#pragma once
#include "Replay.h"
#include "SimMap.h"
#ifdef ARDUINO
#include <Adafruit_GFX.h>
#endif

namespace replay {
// Rasterize north-up first. Axial hex coordinates (q,r) become grid
// coordinates (q + r/2, r*h): each row shifts half a cell to the right.
// Subtract the rider position before scaling by pitch (pixels per spacing).
constexpr float h=.8660254f, pitch=76;
enum class SparkInk : uint8_t { known=1, unseen=2, revisited=4, fresh=5 };
inline SparkInk sparkInk(int q,int r) {
  for (unsigned i=0;i<seen;++i) {
    auto c=cell(i);
    if (c.q!=q || c.r!=r) continue;
    // First touches are unique and time-ordered. A discovery stays green
    // even if the same ride crosses it again. Only older cells turn purple.
    if (i>=knownAtStart) return SparkInk::fresh;
    return c.ms<=elapsed ? SparkInk::revisited : SparkInk::known;
  }
  return SparkInk::unseen;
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
        if (sparkInk(c.q+n.q,c.r+n.r)!=SparkInk::unseen) continue;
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
  if (!simmap::ready()) return;
  std::memset(simmap::map,0,simmap::mapBytes());
  int row=lroundf(p.y/h);
  for (int r=row-4;r<=row+4;++r) {
    int col=lroundf(p.x-.5f*r);
    for (int q=col-3;q<=col+3;++q) {
      int cx=120+lroundf(pitch*(q+.5f*r-p.x)), cy=120+lroundf(pitch*(r*h-p.y));
      auto fill=static_cast<uint8_t>(sparkInk(q,r));
      for (int dy=-44;dy<=44;++dy) {
        if (cy+dy<0 || cy+dy>=240) continue;
        // Inset the fill on all six sides so rotation cannot wash out the grid.
        constexpr float inset=2;
        int half=int(floorf(fminf(pitch/2-inset,pitch-2*inset-2*h*abs(dy))));
        for (int x=cx-half;x<=cx+half;++x)
          if (x>=0 && x<240) simmap::paint((cy+dy)*240+x,fill);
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
        if (v>=0 && v<240 && u>=0 && u<240) simmap::paint(v*240+u,3);
    }
  }
}
// Clockwise from north in the raster (east is +x, south is +y).
// Ignore tiny movements and never infer a bearing from a recording gap.
inline bool bearing(unsigned i,float& angle) {
  if (i+1>=count) return false;
  auto a=point(i),b=point(i+1);
  if (b.gap() || hypotf(b.x-a.x,b.y-a.y)*a.scale<.5f) return false;
  angle=atan2f(b.x-a.x,a.y-b.y);
  return true;
}
inline float course() {
  float angle,other;
  if (!bearing(index,angle)) {
    // Hold the most recent usable direction at stops and at the finish.
    for (unsigned i=index;i>0;--i) if (bearing(i-1,angle)) return angle;
    return 0;
  }
  // Blend contiguous legs around their shared sample, via the shortest arc.
  auto a=point(index),b=point(index+1);
  float window=fminf(500.f,(b.ms-a.ms)*.5f);
  float before=elapsed-a.ms,after=b.ms-elapsed;
  if (before<window && index && bearing(index-1,other)) {
    after=before;
  } else if (!(after<window && bearing(index+1,other))) return angle;
  float delta=other-angle;
  return angle+.5f*(1-after/window)*atan2f(sinf(delta),cosf(delta));
}
// Blend RGB565 directly. Four fractional bits leave enough space between
// red and blue to interpolate both without carrying across channels.
inline uint16_t blend565(unsigned a,unsigned b,unsigned t) {
  unsigned rb=(a&0xf81f)*(16-t)+(b&0xf81f)*t+0x4008;
  unsigned g=(a&0x07e0)*(16-t)+(b&0x07e0)*t+0x100;
  return ((rb>>4)&0xf81f)|((g>>4)&0x07e0);
}
// Rotate the anchors, not the 5x7 glyphs. Emphasize the diagonal dots.
struct Compass {
  struct Mark { int x,y; } marks[16];
  explicit Compass(float angle) {
    for (int i=0;i<16;++i) {
      float a=i*.3926990817f-angle;
      marks[i]={int(lroundf(112*sinf(a))),int(lroundf(-112*cosf(a)))};
    }
  }
  uint16_t ink(int x,int y,uint16_t background) const {
    constexpr uint8_t rows[][7]={
      {17,25,25,21,19,19,17}, // N
      {14,17,17,17,17,17,14}, // O
      {31,1,2,4,8,16,31},     // Z
      {17,17,17,21,21,21,10}  // W
    };
    for (int i=0;i<16;++i) {
      int u=x-marks[i].x,v=y-marks[i].y;
      if (abs(u)>2 || abs(v)>3) continue;
      if (i%4) {
        int d=u*u+v*v;
        if (d==0 || (!(i%2) && d==1)) return 0x9cf3;
        if (d==(i%2?1:2)) return blend565(background,0x9cf3,8);
      } else if (rows[i/4][v+3] & (16>> (u+2))) return i?0xffff:0xf800;
    }
    return background;
  }
};
// Measure running replay only. The first draw after start/resume sets the
// baseline; pauses never contribute to the estimated shortfall at 4 Hz.
inline char latestPerf[192]{};
struct RenderStats {
  uint32_t start=0,frames=0,peak=0;
  uint64_t total=0,screen=0;
  void frame(uint32_t now,bool restart,uint32_t duration,uint32_t display) {
    if (restart) { latestPerf[0]=0; *this=RenderStats{}; start=now; return; }
    ++frames; total+=duration; screen+=display;
    if (duration>peak) peak=duration;
    const uint32_t span=now-start;
    if (span<5000) return;
    const unsigned missed=span/250>frames ? span/250-frames : 0;
    char report[192];
    std::snprintf(report,sizeof report,
      "PERF fps=%.2f avg_ms=%.2f max_ms=%.2f compute_ms=%.2f display_ms=%.2f missed=%u heap=%u\n",
      1000.0*frames/span,total/(1000.0*frames),peak/1000.0,
      (total-screen)/(1000.0*frames),screen/(1000.0*frames),missed,unsigned(ESP.getFreeHeap()));
    std::strcpy(latestPerf,report);
    Serial.print(report);
    *this=RenderStats{}; start=now;
  }
};
template<class Display> void draw(Display& panel,uint32_t now) {
  // Throttle normal motion, but show state changes immediately (dirty).
  // The route clock runs independently in advance(), even on skipped frames.
  if (!dirty && (state!=running || uint32_t(now-painted)<250)) return;
  const bool restart=dirty;
  const uint32_t started=micros();
  uint32_t displayUs=0;
  dirty=false; painted=now;
  float speed; Point p=current(speed); Edge edge(p);
  // Match the iOS movement threshold. current() returns km/h, zero in gaps or at rest.
  const bool flying=speed>=.6f*3.6f;
  raster(p);
  float angle=course(),cs=cosf(angle),sn=sinf(angle);
  Compass compass(angle);
  float dx=cs*edge.x+sn*edge.y,dy=cs*edge.y-sn*edge.x;
  // Printing after the map leaves a visible blank interval on every refresh.
  // Keep the text in screen space so only the map and arrow turn.
  static GFXcanvas1 mask(240,168);
  auto labels=[&](auto& target,bool stencil) {
    auto label=[&](int y,int size,const char* s) {
      target.setTextColor(stencil?1:0xffff);
      target.setTextSize(size);
      target.setCursor(120-3*size*int(std::strlen(s)),stencil?y-32:y);
      target.print(s);
    };
    char text[48];
    std::snprintf(text,sizeof text,"RIDE %s",status()); label(34,2,text);
    std::snprintf(text,sizeof text,"%.1f KM/H",double(speed)); label(55,2,text);
    std::snprintf(text,sizeof text,"%ld m",lroundf(edge.d*p.scale)); label(157,3,text);
    std::snprintf(text,sizeof text,"%.2f KM  %u SP  %u SEC",p.mm()/1e6,seen,large); label(190,1,text);
  };
  const auto* bits=mask.getBuffer();
  if (bits) { mask.fillScreen(0); mask.setTextWrap(false); labels(mask,true); }
  // Grid, known, unseen, trail, revisited, newly discovered (RGB565).
  constexpr uint16_t colors[]={0x21EA,0x2A2C,0x0884,0x07FF,0x6A52,0x046E};
  auto& strip=simmap::strip;
  // Expand palette indices to display colors six rows at a time so we do
  // not need a second full-screen buffer for the rim, arrow and marker.
  for (int top=0;top<240;top+=6) {
    for (int i=0;i<1440;++i) {
      int x=i%240-120,y=top+i/240-120,r=x*x+y*y;
      auto& pixel=strip[i];
      if (r>119*119) { pixel=0; continue; }
      // Sample four neighbours under the rotating compass. Clamp the last
      // row/column and skip interpolation inside flat regions of the map.
      int u=lroundf(16*(120+cs*x-sn*y)),v=lroundf(16*(120+sn*x+cs*y));
      int col=u>>4,row=v>>4;
      int a=row*240+col, b=row<239?a+240:a;
      int right=col<239?1:0;
      auto tl=simmap::ink(a),tr=simmap::ink(a+right);
      auto bl=simmap::ink(b),br=simmap::ink(b+right);
      pixel=colors[tl];
      if (tl!=tr || tl!=bl || tl!=br) {
        auto upper=blend565(pixel,colors[tr],u&15);
        auto lower=blend565(colors[bl],colors[br],u&15);
        pixel=blend565(upper,lower,v&15);
      }
      if (r>=106*106) pixel=compass.ink(x,y,pixel);
      float along=x*dx+y*dy;
      if (along>=93 && 2*fabsf(y*dx-x*dy)<=105-along) pixel=0x07ff;
      pixel=delta::paint(x,y,flying,pixel);
      int bit=(top-32)*240+i;
      if (bits && bit>=0 && bit<240*168 && (bits[bit/8] & (0x80>>(bit%8)))) pixel=0xffff;
    }
    const uint32_t transfer=micros();
    panel.drawRGBBitmap(0,top,strip,240,6);
    displayUs+=uint32_t(micros()-transfer);
  }
  if (!bits) { // Low-memory fallback writes directly to the panel.
    const uint32_t transfer=micros();
    labels(panel,false);
    displayUs+=uint32_t(micros()-transfer);
  }
  static RenderStats stats;
  if (state==running) stats.frame(now,restart,uint32_t(micros()-started),displayUs);
}
}
