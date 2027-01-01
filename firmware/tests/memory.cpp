#include <cassert>
#include <cstring>
#include <string>
#include "BenchHarness.h"
#include "../Jetpack/MissionBench.h"
#include "../Jetpack/SimMap.h"

int main() {
  assert(simmap::ready());
  assert(simmap::mapBytes()==240u*240u/2u);
  assert(simmap::internalBytesSaved()==0);
  assert(simmap::placement()==simmap::Placement::internal);
  char report[160]{};
  simmap::startupReport(report,sizeof report);
  assert(std::strstr(report,"PSRAM total=")!=nullptr);
  assert(std::strstr(report,"PSRAM free=")!=nullptr);
  assert(std::strstr(report,"placement=internal")!=nullptr);
  simmap::paint(17,9);
  assert(simmap::ink(17)==9);
  puts("PASS: packed map storage reports safe host fallback and accessors");
}
