// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#ifndef RUNNER_CRASH_RECORD_H_
#define RUNNER_CRASH_RECORD_H_

#include <cstddef>
#include <cstdint>

namespace slimm {

/// Text built inside a crash handler: a fixed buffer that never allocates and
/// drops whatever no longer fits.
class CrashText {
 public:
  static constexpr std::size_t kCapacity = 1024;

  void Append(const char* text) {
    while (text != nullptr && *text != '\0') Put(*text++);
  }

  void Hex(std::uint64_t value) {
    char digits[16];
    int count = 0;
    do {
      digits[count++] = "0123456789ABCDEF"[value & 0xF];
      value >>= 4;
    } while (value != 0);
    Append("0x");
    while (count > 0) Put(digits[--count]);
  }

  void Decimal(std::uint64_t value, int width = 1) {
    char digits[20];
    int count = 0;
    do {
      digits[count++] = static_cast<char>('0' + value % 10);
      value /= 10;
    } while (value != 0);
    for (int pad = count; pad < width; ++pad) Put('0');
    while (count > 0) Put(digits[--count]);
  }

  const char* data() const { return data_; }
  std::size_t size() const { return size_; }

 private:
  void Put(char c) {
    if (size_ < kCapacity) data_[size_++] = c;
  }

  char data_[kCapacity] = {};
  std::size_t size_ = 0;
};

/// What the crash handler learned about one unhandled exception.
struct CrashFacts {
  std::uint32_t code = 0;
  /// The faulting module's file name, or null when the address is in none.
  const char* module = nullptr;
  /// The offset from that module's base, or the raw address without one.
  std::uint64_t offset = 0;
  std::uint32_t thread = 0;
  int year = 0, month = 0, day = 0, hour = 0, minute = 0, second = 0;
  const char* version = nullptr;
};

/// The `key=value` lines `previous_crash.dart` reads on the next launch.
inline void FormatCrashRecord(const CrashFacts& facts, CrashText& out) {
  out.Append("code=");
  out.Hex(facts.code);
  if (facts.module != nullptr) {
    out.Append("\nmodule=");
    out.Append(facts.module);
    out.Append("\noffset=");
  } else {
    out.Append("\naddress=");
  }
  out.Hex(facts.offset);
  out.Append("\nthread=");
  out.Decimal(facts.thread);
  out.Append("\ntime=");
  out.Decimal(static_cast<std::uint64_t>(facts.year), 4);
  out.Append("-");
  out.Decimal(static_cast<std::uint64_t>(facts.month), 2);
  out.Append("-");
  out.Decimal(static_cast<std::uint64_t>(facts.day), 2);
  out.Append("T");
  out.Decimal(static_cast<std::uint64_t>(facts.hour), 2);
  out.Append(":");
  out.Decimal(static_cast<std::uint64_t>(facts.minute), 2);
  out.Append(":");
  out.Decimal(static_cast<std::uint64_t>(facts.second), 2);
  out.Append("Z");
  if (facts.version != nullptr) {
    out.Append("\nversion=");
    out.Append(facts.version);
  }
  out.Append("\n");
}

}  // namespace slimm

#endif  // RUNNER_CRASH_RECORD_H_
