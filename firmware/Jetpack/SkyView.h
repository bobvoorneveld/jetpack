  #pragma once
#include <cstdint>
#include <string_view>
#include <cstdio>

// Legacy NEO-6M GSV, after frame/checksum verification. Never supplies a position.
class SkyView {
  using Field=std::string_view;
  int next_=0, count_=0, best_=-1;
  char source_=0;
  std::uint32_t started_=0, completed_=0;
  static int number(Field s, int limit) {
    if (s.empty() || s.size()>3) return -1;
    int n=0;
    for (char c:s) {
      if (c<'0' || c>'9') return -1;
      n=n*10+(c-'0');
    }
    return n<=limit?n:-1;
  }
public:
  char view[4]="--", peak[4]="--";
  void expire(std::uint32_t now) {
    // Abandon an incomplete sequence sooner than we hide the last complete
    // reading. This keeps the display steady while the next parts arrive.
    if (now-completed_>=5000) {
      std::snprintf(view,sizeof view,"--");
      std::snprintf(peak,sizeof peak,"--");
    }
    if (now-started_>=2000) next_=0;
  }
  bool feed(Field body,std::uint32_t now) {
    expire(now);
    const int expected=next_;
    next_=0;
    Field f[20];
    int size=0;
    for (;;) {
      if (size==20) return false;
      auto end=body.find(',');
      f[size++]=body.substr(0,end);
      if (end==Field::npos) break;
      body.remove_prefix(end+1);
    }
    if (size<4) return false;
    const int total=number(f[1],9), part=number(f[2],9), count=number(f[3],36);
    // Each part lists up to four satellites (ID, elevation, azimuth, signal).
    // The count covers the whole sequence, so never add counts across parts.
    if (count<0 || part<1 || part>total || total!=(count?(count+3)/4:1)) return false;
    const int entries=part==total?count-4*(part-1):4;
    if (size!=4+4*entries) return false;
    if (part==1) {
      source_=f[0][2]; started_=now; best_=-1; count_=count;
    } else if (part!=expected || source_!=f[0][2] || count!=count_) return false;
    for (int i=4;i<size;i+=4) {
      if (number(f[i],999)<1 || (!f[i+1].empty() && number(f[i+1],90)<0) ||
          (!f[i+2].empty() && number(f[i+2],359)<0)) return false;
      if (f[i+3].empty()) continue;
      const int signal=number(f[i+3],99);
      if (signal<0) return false;
      if (signal>best_) best_=signal;
    }
    if (part<total) next_=part+1;
    else {
      // PEAK is the strongest reported signal in this cycle, not an average
      // or a measure of position accuracy. Missing signals stay unknown.
      completed_=now;
      std::snprintf(view,sizeof view,"%d",count);
      if (best_<0) std::snprintf(peak,sizeof peak,"--");
      else std::snprintf(peak,sizeof peak,"%d",best_);
    }
    return true;
  }
};
