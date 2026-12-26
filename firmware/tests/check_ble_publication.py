"""Exercise the sketch's upload handoff with an instrumented critical section."""
from pathlib import Path
import subprocess
import tempfile

source = (Path(__file__).resolve().parents[1] / 'Jetpack/DebugBLE.h').read_text()
start = source.index('  char upload[')
end = source.index('  char verb[', start)
harness = r'''
#include <cassert>
#include <cstring>
#include <cstdint>
int mux;
bool locked = false;
void portENTER_CRITICAL(int*) { assert(!locked); locked = true; }
void portEXIT_CRITICAL(int*) { assert(locked); locked = false; }
namespace bleMailbox {
  char pending[160] = "e";
  unsigned pendingSize = 1;
  bool processing = false;
  struct Result {
    bool error = false;
    void operator=(bool value) {
      assert(locked && processing);
      error = value;
    }
  } requestError;
}
namespace replay {
  enum class UploadOwner { usb, ble };
  UploadOwner uploadOwner = UploadOwner::ble;
  bool loading=false, active=false, uploadError=false, succeed=false;
  int state=0, ended=1;
  unsigned received=0;
  void uploadTick(uint32_t) {}
  bool uploadCommand(const char*, size_t, uint32_t) {
    assert(!locked && bleMailbox::processing);
    received = succeed ? 40 : 0;
    return succeed;
  }
}
bool cachedLoading,cachedUploadSession,cachedUploadError,cachedUsbSession,cachedActive,cachedCanBegin;
unsigned cachedReceived;
void run(uint32_t now) {
''' + source[start:end] + r'''
}
int main() {
  run(1);
  assert(!locked && !bleMailbox::processing && bleMailbox::requestError.error);
  bleMailbox::pendingSize=1;
  replay::succeed=true;
  run(2);
  assert(!locked && !bleMailbox::processing && !bleMailbox::requestError.error && cachedReceived==40);
}
'''
with tempfile.TemporaryDirectory() as tmp:
    binary = Path(tmp) / 'publication'
    subprocess.run(['c++', '-std=c++17', '-Wall', '-Wextra', '-Werror', '-pedantic', '-x', 'c++', '-', '-o', str(binary)], input=harness, text=True, check=True)
    subprocess.run([str(binary)], check=True)
print('PASS: unlocked upload processing and locked result publication on failure and retry')
