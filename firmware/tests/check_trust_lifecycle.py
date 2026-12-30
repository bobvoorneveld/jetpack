"""Exercise the actual display decision and status callback without an ESP32."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1] / 'Jetpack'
source = (root / 'DebugBLE.h').read_text()
sketch = (root / 'Jetpack.ino').read_text()
assert 'if (!savedTrust && digitalRead(0))' not in source
assert '(!released && !savedTrust)' not in source
assert 'const bool available=configured &&' not in source
assert 'const bool available=!replay::active && !replay::loading' in source
assert 'const bool pairAvailable=configured && available' in source
assert 'pairAvailable && !disconnected' in source
assert 'const bool trustEligible=available && !pairRun::busy() && !savedTrust' in source
assert 'setup:%d,wc:%d' not in source
assert 'setup:%d wc:%d' in source
assert 'trustFlow.credentials.secret' in source
status_build = source.split('snprintf(text', 1)[1].split('portENTER_CRITICAL', 1)[0]
assert 'secret' not in status_build.lower()
assert 'inline localTrust::Restart trustRestart;' in source
assert 'trustRestart.arm(' in source
assert 'bool restartPending()' in source
assert 'bool restartReady(' in source
assert 'AUTOMATISCH' in source and 'HERSTARTEN' in source
assert 'ESP.restart()' not in source
assert sketch.count('ESP.restart()') == 1
loop = sketch.split('void loop() {', 1)[1]
assert loop.index('debugBLE::restartPending()') < loop.index('bench.tick(now)')
assert loop.index('debugBLE::restartReady(now)') < loop.index('ESP.restart()')
display = source[source.rindex('  return pairing'):].split(';', 1)[0]
status = source.split('if (n==6 && !memcmp(data,"status",6)) {', 1)[1].split('} else', 1)[0]
program = '''
#include "LocalTrust.h"
#include <cstdio>
#include <cstring>
namespace replay {bool active=false;}
struct MissionBench {enum {live}; int mode=live;} bench;
bool pairing=false,waiting=false,savedTrust=false;
localTrust::Flow trustFlow;
localTrust::Recovery trustRecovery;
bool ownsDisplay(){''' + display + ''';}
int main(){
  using localTrust::State;
  int errors=0;
  if(ownsDisplay()) return 1;
  savedTrust=waiting=true;
  if(ownsDisplay()){puts("Saved mode blocks GPS before contact");++errors;}
  savedTrust=waiting=false;
  for(auto state:{State::waiting,State::persisting}) {
    trustFlow.state=state;
    if(!ownsDisplay()){puts("GPS can overwrite comparison");++errors;}
  }
  trustFlow.state=State::off;
  trustRecovery.awaitingRelease=true;
  if(!ownsDisplay()){puts("GPS can overwrite recovery");++errors;}
  trustRecovery.awaitingRelease=false;trustRecovery.awaitingConfirm=true;
  if(!ownsDisplay()) ++errors;
  trustRecovery.awaitingConfirm=false;
  if(ownsDisplay()) ++errors;
  trustFlow.state=State::saved;
  if(!ownsDisplay()){puts("Missing saved prompt");++errors;}
  bool firstStatus=false,contacted=true,trustAcknowledged=false;
  const auto cachedTrustState=State::saved;
  char reply[32]={},snapshot[]="lt:saved";
  ''' + status + '''
  if(trustAcknowledged){puts("Status request acknowledged before BLE read");++errors;}
  if(firstStatus || strcmp(reply,snapshot)) ++errors;
  return errors;
}
'''
with tempfile.TemporaryDirectory() as tmp:
    binary = Path(tmp) / 'trust'
    subprocess.run(['c++', '-std=c++17', '-include', 'initializer_list', '-I', str(root),
                    '-x', 'c++', '-', '-o', str(binary)], input=program, text=True, check=True)
    subprocess.run([binary], check=True)
print('PASS: exclusive trust display and non-acknowledging status request')
