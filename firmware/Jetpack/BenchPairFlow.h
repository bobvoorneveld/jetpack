#pragma once
#include <cstdint>
namespace benchFlow {
enum class Job { none, create, poll, sign, cancel };
enum class State { idle, connecting, lookup, compare, signing, cancelling, cancelled, failed, expired, proof };
struct Flow {
  State state=State::idle;
  uint64_t epoch=0, deadline=0;
  uint32_t began=0, last=0, edge=0;
  bool armed=false, timing=false, invited=false;
  Job running=Job::none;
  const char* label() const {
    static constexpr const char* names[]={"idle","connecting","lookup","compare","signing","cancelling","cancelled","failed","expired","proof"};
    return names[static_cast<unsigned>(state)];
  }
  uint64_t utc(uint32_t now) const { return epoch+uint32_t(now-began)/1000; }
  bool active() const { return state>=State::connecting && state<=State::cancelling; }
  bool start(uint64_t time,uint32_t now) {
    if (active() || running!=Job::none || state==State::proof || time<1767225600 || time>4102444800ULL) return false;
    *this=Flow{};
    epoch=time; began=now; deadline=time+300; state=State::connecting;
    return true;
  }
  void stop() {
    if (active() && state!=State::signing) state=State::cancelling;
  }
  Job next(uint32_t now,bool online,bool down) {
    if (!active()) return Job::none;
    if (utc(now)>=deadline) { state=State::expired; return Job::none; }
    if (running!=Job::none) return Job::none;
    if (state==State::cancelling && !invited) { state=State::cancelled; return Job::none; }
    if (!online) {
      if (state!=State::connecting || uint32_t(now-began)>=15000) state=State::failed;
      return Job::none;
    }
    if (state==State::cancelling) return running=Job::cancel;
    if (state==State::connecting) return running=Job::create;
    if (state==State::lookup && uint32_t(now-last)>=5000) return running=Job::poll;
    if (state==State::compare) {
      // Require stable release after drawing, then a separate stable press.
      if (down!=armed) timing=false;
      else if (!timing) { timing=true; edge=now; }
      else if (uint32_t(now-edge)>=80) {
        timing=false;
        if (!armed) armed=true;
        else { state=State::signing; return running=Job::sign; }
      }
    }
    return Job::none;
  }
  void done(Job job,bool ok,uint32_t now,uint64_t expires,bool compare) {
    if (job==Job::none || job!=running) return;
    running=Job::none;
    if (!active()) return;
    if (expires && expires<deadline) deadline=expires;
    if (utc(now)>=deadline) { state=State::expired; return; }
    if (!ok) { state=State::failed; return; }
    if (job==Job::cancel) { state=State::cancelled; return; }
    if (job==Job::sign) { state=State::proof; return; }
    invited=true; last=now;
    if (state!=State::cancelling) state=compare?State::compare:State::lookup;
  }
};
}
