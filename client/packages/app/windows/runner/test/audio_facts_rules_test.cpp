// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Run by scripts/lib/test_windows_runner_logic.py; no Windows headers needed.
#include <cstdio>

#include "../audio_facts_rules.h"

namespace {

using slimm_audio::Enumerator;

int g_failures = 0;

#define CHECK(condition)                                                   \
  do {                                                                     \
    if (!(condition)) {                                                    \
      std::fprintf(stderr, "%s:%d: %s\n", __FILE__, __LINE__, #condition); \
      ++g_failures;                                                        \
    }                                                                      \
  } while (0)

void TheEndpointNamesItsBus() {
  CHECK(Enumerator("BTHHFENUM", "") == "BTHHFENUM");
  CHECK(Enumerator("usb", "") == "USB");
}

void TheParentNamesABusTheEndpointDoesNot() {
  CHECK(Enumerator("MMDEVAPI",
                   "{2}.\\\\?\\bthhfenum#bthhfpaudio#8&1#{guid}") ==
        "BTHHFENUM");
  CHECK(Enumerator("", "{1}.BTHENUM\\{0000110B}_LOCALMFG\\7&1") == "BTHENUM");
  CHECK(Enumerator("", "{2}.\\\\?\\usb#vid_046d&pid_0abd#1#{guid}") == "USB");
}

void AnUnknownBusStaysAsReported() {
  CHECK(Enumerator("HDAUDIO", "{2}.\\\\?\\hdaudio#func_01#{guid}") ==
        "HDAUDIO");
  CHECK(Enumerator("", "").empty());
  CHECK(Enumerator("", "{2}.\\\\?\\root#usbaudio_virtual") == "");
}

}  // namespace

int main() {
  TheEndpointNamesItsBus();
  TheParentNamesABusTheEndpointDoesNot();
  AnUnknownBusStaysAsReported();
  return g_failures == 0 ? 0 : 1;
}
