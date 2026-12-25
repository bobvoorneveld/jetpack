#pragma once
#include <stdint.h>
struct Color { uint8_t red, green, blue; };
// Fade up for 1.5 seconds and down for 1.5 seconds.
inline Color pulse(uint32_t milliseconds) {
  const uint32_t phase = milliseconds % 3000;
  const uint32_t ramp = phase <= 1500 ? phase : 3000 - phase;
  const uint8_t brightness = 2 + 46 * ramp / 1500;
  return {0, brightness, brightness};
}
