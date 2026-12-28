#pragma once
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <cstring>
#ifdef ARDUINO
#include <esp_random.h>
#endif

constexpr std::size_t bleProofLength=8;
constexpr std::size_t bleProofDisplayLength=9;

inline void generateBleProof(char* out) {
  constexpr std::uint64_t sampleSpace=std::uint64_t(UINT32_MAX)+1;
  constexpr std::uint64_t acceptedLimit=sampleSpace-(sampleSpace%26);
  for (std::size_t i=0;i<bleProofLength;++i) {
    std::uint32_t sample;
    do { sample=esp_random(); } while (std::uint64_t(sample)>=acceptedLimit);
    out[i]=static_cast<char>('A'+sample%26);
  }
  out[bleProofLength]=0;
}

inline bool formatBleProofDisplay(const char* proof,char* out,std::size_t capacity) {
  if (!proof || !out || capacity<=bleProofDisplayLength || std::strlen(proof)!=bleProofLength) return false;
  for (std::size_t i=0;i<bleProofLength;++i)
    if (proof[i]<'A' || proof[i]>'Z') return false;
  int written=std::snprintf(out,capacity,"%.4s %.4s",proof,proof+4);
  return written==static_cast<int>(bleProofDisplayLength);
}
