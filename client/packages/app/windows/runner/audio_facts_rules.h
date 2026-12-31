// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#ifndef RUNNER_AUDIO_FACTS_RULES_H_
#define RUNNER_AUDIO_FACTS_RULES_H_

#include <cctype>
#include <string>

namespace slimm_audio {

inline std::string Upper(std::string text) {
  for (char& c : text) {
    c = static_cast<char>(std::toupper(static_cast<unsigned char>(c)));
  }
  return text;
}

inline bool IsKnownBus(const std::string& enumerator) {
  return enumerator == "BTHHFENUM" || enumerator == "BTHENUM" ||
         enumerator == "BTHLEENUM" || enumerator == "USB";
}

/// The bus named in the id of the device behind an endpoint, or empty.
inline std::string BusInDeviceId(const std::string& device_id) {
  const std::string id = Upper(device_id);
  for (const char* bus : {"BTHHFENUM", "BTHLEENUM", "BTHENUM", "USB"}) {
    const std::string name(bus);
    // The bus is followed by '#' in an interface path and by '\' in an instance id.
    if (id.find(name + "#") != std::string::npos ||
        id.find(name + "\\") != std::string::npos) {
      return name;
    }
  }
  return std::string();
}

/// The endpoint's own enumerator where it names a bus, else the parent device's.
inline std::string Enumerator(const std::string& endpoint,
                              const std::string& parent_id) {
  const std::string own = Upper(endpoint);
  if (IsKnownBus(own)) return own;
  const std::string parent = BusInDeviceId(parent_id);
  return parent.empty() ? own : parent;
}

}  // namespace slimm_audio

#endif  // RUNNER_AUDIO_FACTS_RULES_H_
