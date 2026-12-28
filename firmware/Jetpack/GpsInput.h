#pragma once
#include "GpsParser.h"
#include "SkyView.h"
#include <cstddef>
#include <cstdint>

// A bounded UART sentence framer around the shared, host-tested parser.
class GpsInput {
public:
  SkyView sky;
  // USED is the last satellite count from a GGA position report. Keep it
  // separately because RMC reports validity but has no count. Zero is a
  // reported value; "--" means we have no recent report.
  const char* used(std::uint32_t now) {
    if (now-usedAt_>=2000) used_[0]=0;
    return used_[0]?used_:"--";
  }
  std::uint32_t bytes=0, accepted=0, ignored=0, errors=0;
  void ingest(char c, std::uint32_t now) {
    ++bytes;
    if ((length_ || dropping_) && seenBytes_ && std::uint32_t(now-lastByte_)>=2000) {
      ++errors;
      length_=0;
      dropping_=false;
    }
    seenBytes_=true;
    lastByte_=now;
    if (dropping_) {
      if (c=='\n') { ++errors; dropping_=false; length_=0; }
      return;
    }
    if (c=='$' && length_) { ++errors; length_=0; }
    if (c=='\n') {
      if (length_) process(std::string_view(line_,length_),now);
      length_=0; dropping_=false; return;
    }
    if (!length_ && c!='$') return;
    if (length_==sizeof line_) { dropping_=true; return; }
    line_[length_++]=c;
  }
  gps::Fix fix(std::uint32_t now) { return parser_.read(now); }
  const char* status(std::uint32_t now) {
    // Check three different things: are bytes arriving, can we interpret
    // recent messages, and does the receiver actually have a position?
    if (!seenBytes_) return "NO GPS DATA";
    if (std::uint32_t(now-lastByte_)>=2000) return "GPS DATA LOST";
    if (!seenMessage_ || std::uint32_t(now-lastMessage_)>=2000) return "GPS DATA INVALID";
    return fix(now).valid ? "GPS FIX" : "GPS SEARCH";
  }
private:
  char used_[4]{};
  std::uint32_t usedAt_=0;
  void process(std::string_view line, std::uint32_t now) {
    const auto tag=line.substr(0,6);
    if (line.size()<10 || !gps::Parser::validFrame(line) || line[6]!=',' ||
        tag.substr(1).find_first_not_of("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")!=std::string_view::npos) {
      ++errors; return;
    }
    if (tag=="$GPGSV" || tag=="$GNGSV") {
      // Satellite visibility can establish communication, never a fix.
      if (!sky.feed(line.substr(0,line.find('*')),now)) { ++errors; return; }
    } else if (tag!="$GPGGA" && tag!="$GNGGA" && tag!="$GPRMC" && tag!="$GNRMC") {
      ++ignored; return;
    } else if (!parser_.feed(line,now)) { ++errors; return; }
    if (tag=="$GPGGA" || tag=="$GNGGA") {
      usedAt_=now;
      std::snprintf(used_,sizeof used_,"%u",fix(now).satellites);
    }
    ++accepted; seenMessage_=true; lastMessage_=now;
  }
  gps::Parser parser_;
  char line_[81]{}; // At most 80 printable bytes plus an optional trailing CR.
  std::size_t length_=0;
  bool dropping_=false;
  bool seenBytes_=false, seenMessage_=false;
  std::uint32_t lastByte_=0, lastMessage_=0;
};
