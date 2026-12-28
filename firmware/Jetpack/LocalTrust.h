#pragma once
#include <cstddef>
#include <cstdint>
#include <cstring>

namespace localTrust {
constexpr uint32_t compareTimeoutMs=45000;
constexpr uint32_t savedTimeoutMs=5000;
constexpr uint32_t restartDelayMs=3000;
constexpr uint32_t recoveryHoldMs=5000;
constexpr uint32_t recoveryConfirmMs=10000;

struct Credentials {
  char id[9]{};
  char secret[65]{};
};

inline bool uppercaseHex(const char* text,std::size_t size) {
  for (std::size_t i=0;i<size;++i) {
    if (!((text[i]>='0' && text[i]<='9') || (text[i]>='A' && text[i]<='F'))) return false;
  }
  return true;
}

inline bool validCommand(const char* command,std::size_t size) {
  if (!command || size!=79 || std::memcmp(command,"trust:",6) || command[14]!=':' ||
      !uppercaseHex(command+6,8) || !uppercaseHex(command+15,64)) return false;
  return true;
}

inline bool parse(const char* command,std::size_t size,Credentials& out) {
  if (!validCommand(command,size)) return false;
  std::memcpy(out.id,command+6,8);
  out.id[8]=0;
  std::memcpy(out.secret,command+15,64);
  out.secret[64]=0;
  return true;
}

enum class State : uint8_t { off,waiting,persisting,saved,error };
enum class Label : uint8_t { off,wait,saved,error };

struct Flow {
  State state=State::off;
  Credentials credentials{};
  uint32_t started=0;
  uint32_t savedAt=0;
  uint32_t random=0;
  uint32_t code=0;
  bool stopService=false;

  bool begin(const char* command,std::size_t size,uint32_t now,bool eligible) {
    Credentials candidate{};
    if (!eligible || state!=State::off || !parse(command,size,candidate)) return false;
    credentials=candidate;
    code=random%1000000;
    started=now;
    state=State::waiting;
    return true;
  }
  bool confirm(uint32_t now,bool pressed) {
    if (state!=State::waiting || uint32_t(now-started)>=compareTimeoutMs || !pressed) return false;
    state=State::persisting;
    return true;
  }
  void persisted(bool success,uint32_t now) {
    std::memset(credentials.secret,0,sizeof credentials.secret);
    state=success?State::saved:State::error;
    savedAt=now;
  }
  bool expire(uint32_t now) {
    if (state==State::waiting && uint32_t(now-started)>=compareTimeoutMs) {
      fail(now); return true;
    }
    if ((state==State::saved || state==State::error) && uint32_t(now-savedAt)>=savedTimeoutMs) {
      stopService=true; return true;
    }
    return false;
  }
  void cancel() {
    if (state==State::saved) return;
    std::memset(&credentials,0,sizeof credentials);
    state=State::off;
  }
  void fail(uint32_t now) {
    if (state==State::saved) return;
    cancel();state=State::error;savedAt=now;
  }
  void disconnect() {
    if (state==State::waiting || state==State::persisting) cancel();
  }
  Label label(uint32_t now) {
    expire(now);
    switch (state) {
      case State::waiting: case State::persisting: return Label::wait;
      case State::saved: return Label::saved;
      case State::error: return Label::error;
      case State::off: return Label::off;
    }
    return Label::error;
  }
};

struct Restart {
  bool armed=false;
  bool issued=false;
  uint32_t savedAt=0;
  bool arm(uint32_t now,bool physicalConfirmation,bool stored,bool bootstrapActive) {
    if (armed || issued || !physicalConfirmation || !stored || !bootstrapActive) return false;
    armed=true;savedAt=now;return true;
  }
  bool pending() const {return armed && !issued;}
  bool blocksControls() const {return pending();}
  bool ready(uint32_t now,bool buttonPressed,bool idle) {
    if (!pending() || uint32_t(now-savedAt)<restartDelayMs || buttonPressed || !idle) return false;
    issued=true;armed=false;return true;
  }
};

struct Recovery {
  bool holding=false;
  bool awaitingRelease=false;
  bool awaitingConfirm=false;
  bool promptPending=false;
  bool dismissPending=false;
  uint32_t pressedAt=0;
  uint32_t releasedAt=0;
  void reset(bool dismiss) {
    dismissPending=dismiss && (awaitingRelease || awaitingConfirm);
    holding=false;awaitingRelease=false;awaitingConfirm=false;promptPending=false;
  }
  bool takePrompt() {const bool value=promptPending;promptPending=false;return value;}
  bool takeDismiss() {const bool value=dismissPending;dismissPending=false;return value;}
  bool tick(uint32_t now,bool pressed,bool eligible) {
    if (!eligible) {reset(true);return false;}
    if (awaitingConfirm) {
      if (uint32_t(now-releasedAt)>=recoveryConfirmMs) {reset(true);return false;}
      if (pressed) {reset(false);return true;}
      return false;
    }
    if (awaitingRelease) {
      if (!pressed) {awaitingRelease=false;awaitingConfirm=true;releasedAt=now;}
      return false;
    }
    if (pressed) {
      if (!holding) {holding=true;pressedAt=now;}
      if (uint32_t(now-pressedAt)>=recoveryHoldMs) {
        holding=false;awaitingRelease=true;promptPending=true;
      }
      return false;
    }
    holding=false;
    return false;
  }
};
}
