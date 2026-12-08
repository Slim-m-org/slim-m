// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#include <cstdio>
#include <string>

#include "../crash_record.h"

namespace {

int g_failures = 0;

#define CHECK_EQ(actual, expected)                                       \
  do {                                                                   \
    if ((actual) != (expected)) {                                        \
      std::fprintf(stderr, "%s:%d: got\n%s\nwant\n%s\n", __FILE__,       \
                   __LINE__, std::string(actual).c_str(),                \
                   std::string(expected).c_str());                       \
      ++g_failures;                                                      \
    }                                                                    \
  } while (0)

std::string Text(const slimm::CrashText& text) {
  return std::string(text.data(), text.size());
}

slimm::CrashFacts Facts() {
  slimm::CrashFacts facts;
  facts.code = 0xC0000005;
  facts.module = "libwebrtc.dll";
  facts.offset = 0x1a2b3c;
  facts.thread = 1234;
  facts.year = 2026;
  facts.month = 12;
  facts.day = 8;
  facts.hour = 7;
  facts.minute = 3;
  facts.second = 0;
  facts.version = "0.148.0+148";
  return facts;
}

void ACrashInAModuleNamesItAndTheOffset() {
  slimm::CrashText text;
  slimm::FormatCrashRecord(Facts(), text);
  CHECK_EQ(Text(text),
           std::string("code=0xC0000005\nmodule=libwebrtc.dll\n"
                       "offset=0x1A2B3C\nthread=1234\n"
                       "time=2026-12-08T07:03:00Z\nversion=0.148.0+148\n"));
}

void ACrashOutsideEveryModuleGivesTheRawAddress() {
  slimm::CrashFacts facts = Facts();
  facts.module = nullptr;
  facts.offset = 0x7FF612340000ULL;
  facts.version = nullptr;
  slimm::CrashText text;
  slimm::FormatCrashRecord(facts, text);
  CHECK_EQ(Text(text),
           std::string("code=0xC0000005\naddress=0x7FF612340000\n"
                       "thread=1234\ntime=2026-12-08T07:03:00Z\n"));
}

void ZeroStillPrintsADigit() {
  slimm::CrashText text;
  text.Hex(0);
  text.Decimal(0);
  CHECK_EQ(Text(text), std::string("0x00"));
}

void AFullBufferDropsTheRest() {
  slimm::CrashText text;
  const std::string chunk(100, 'a');
  for (int i = 0; i < 20; ++i) text.Append(chunk.c_str());
  CHECK_EQ(std::to_string(text.size()),
           std::to_string(slimm::CrashText::kCapacity));
}

}  // namespace

int main() {
  ACrashInAModuleNamesItAndTheOffset();
  ACrashOutsideEveryModuleGivesTheRawAddress();
  ZeroStillPrintsADigit();
  AFullBufferDropsTheRest();
  if (g_failures != 0) {
    std::fprintf(stderr, "%d check(s) failed\n", g_failures);
    return 1;
  }
  return 0;
}
