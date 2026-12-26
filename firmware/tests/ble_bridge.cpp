struct SerialStub { void print(const char*) {} };
SerialStub Serial;
#include "../Jetpack/BleMailbox.h"
#include <cstdio>
#include <cstring>
#include <iostream>
#include <string>

int main() {
  std::string line;
  uint32_t now=0;
  while (std::getline(std::cin,line)) {
    char reply[32]{};
    bleMailbox::receive(reinterpret_cast<const uint8_t*>(line.data()),line.size(),reply,sizeof reply);
    std::puts(reply);
    bleMailbox::loop(now++);
  }
}
