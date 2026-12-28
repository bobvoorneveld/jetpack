#pragma once
#include <cstdint>

namespace delta {
// Screen-space version of the iOS Delta.swift polygons. Both maps already
// rotate under the rider, so the nose always points up. Coordinates are
// relative to the rider; the notch leaves the trail visible at rest.
inline uint16_t sample(float x,float y,bool flying,uint16_t map) {
  constexpr uint16_t ink=0x0907;
  float a=x<0?-x:x;
  float side=35*a-17*(y+21), tail=17*(y-8)-6*a;
  if (side<=39 && tail<=18) {
    if (side>=-39 || tail>=-18) return ink;
    if (11*a<=4*(y+7) && y<=2+a/2) return ink;
    if (x<0 && 25*a<=12*(y+15) && 12*(y-5)<=5*a) return 0x47da;
    return 0xffff;
  }
  if (flying && y>=7 && 3*a<=22-y) return 9*a<=2*(16-y)?0xffe0:0xfd00;
  return map;
}

// Four subpixel samples only inside the small sprite. Composite directly
// over the map strip to avoid a separate erase/redraw pass on the panel.
inline uint16_t paint(int x,int y,bool flying,uint16_t map) {
  if (x < -19 || x > 19 || y < -24 || y > 22) return map;
  unsigned rb=0,g=0;
  for (int i=0;i<4;++i) {
    auto c=sample(x+((i&1)?.25f:-.25f),y+((i&2)?.25f:-.25f),flying,map);
    rb+=c&0xf81f; g+=c&0x07e0;
  }
  return ((rb>>2)&0xf81f)|((g>>2)&0x07e0);
}
} // namespace delta
