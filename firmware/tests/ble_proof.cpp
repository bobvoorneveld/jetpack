#include <cassert>
#include <cstdint>
#include <cstring>

std::uint32_t randomValues[] = {0xffffffffu, 25u, 51u, 77u, 103u, 129u, 155u, 181u, 207u};
std::size_t randomIndex = 0;
std::uint32_t esp_random() { return randomValues[randomIndex++]; }

#include "../Jetpack/BleProof.h"

int main() {
  char proof[9]{};
  generateBleProof(proof);
  assert(!std::strcmp(proof,"ZZZZZZZZ"));
  assert(randomIndex==9);

  char display[10]{};
  formatBleProofDisplay(proof,display,sizeof display);
  assert(!std::strcmp(display,"ZZZZ ZZZZ"));
  assert(display[4]==' ');
  puts("PASS: eight independent uppercase proof characters and display spacing");
}
