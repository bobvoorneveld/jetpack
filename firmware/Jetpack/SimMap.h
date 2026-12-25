#pragma once
#include <cmath>
#include <cstdint>

// Synthetic fixture only: six 40 m legs around a previously explored centre.
namespace simmap {
struct Cell { int q,r; };
constexpr Cell neighbors[]={{0,-1},{1,-1},{1,0},{0,1},{-1,1},{-1,0}};
constexpr Cell explored[]={{0,0},{0,-1},{1,-1},{1,0},{0,1},{-1,1},{-1,0},{2,-1},{2,0},{-1,-1}};
constexpr float cosine30=0.8660254f;
struct Scene {
  Cell cells[sizeof explored/sizeof(Cell)];
  float fraction, dx=0, dy=0, range=100;
  bool visited(int q,int r) const {
    for (auto c:cells) if (c.q==q && c.r==r) return true;
    return false;
  }
  explicit Scene(unsigned meters) : fraction((meters%40)/40.f) {
    // Rotate axial coordinates so the active leg always runs up the screen
    // from (-1,1) to (-1,0). Rider is the screen origin.
    int turn=(meters/40+2)%6;
    int index=0;
    for (auto c:explored) {
      for (int i=0;i<turn;++i) c={c.q+c.r,-c.q};
      cells[index++]=c;
    }
    for (auto c:cells) for (auto n:neighbors) {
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

// Six rows at a time: no full framebuffer on the microcontroller.
template<class Display> void draw(Display& panel,const Scene& scene,uint16_t cyan) {
  static uint16_t strip[240*6];
  constexpr int pitch=44;
  for (int top=0;top<240;top+=6) {
    for (auto& pixel:strip) pixel=0x21EA;
    for (int col=-4;col<=4;++col) for (int row=-5;row<=5;++row) {
      int cy=120+lroundf(pitch*(row+col*.5f+scene.fraction));
      if (cy<top-22 || cy>top+27) continue;
      int cx=120+lroundf(pitch*col*cosine30);
      uint16_t fill=scene.visited(col-1,row+1) ? 0x136D : 0x0884;
      for (int j=0;j<6;++j) {
        int dy=std::abs(top+j-cy);
        if (dy>=22) continue;
        int half=int((pitch-dy)*.57735027f)-1;
        for (int x=cx-half;x<=cx+half;++x)
          if (x>=0 && x<240) strip[j*240+x]=fill;
      }
    }
    for (int i=0;i<1440;++i) {
      int x=i%240-120,y=top+i/240-120,r2=x*x+y*y;
      auto& p=strip[i];
      if (r2>119*119) {p=0; continue;}
      if (r2>=113*113) p=r2<116*116 ? 0x44D4 : 0x0884;
      if ((std::abs(x)<=58 && y>=-79 && y<=-58) ||
          (std::abs(x)<=45 && y>=40 && y<=84)) p=0x0002;
      float along=x*scene.dx+y*scene.dy;
      if (along>=100 && 2*fabsf(y*scene.dx-x*scene.dy)<=117-along) p=cyan;
      if (y>=-15 && y<=11 && 2*std::abs(x)<=y+15 && y<=5+std::abs(x)/2)
        p=x<0 ? 0xFFFF : cyan;
    }
    panel.drawRGBBitmap(0,top,strip,240,6);
  }
}
} // namespace simmap
