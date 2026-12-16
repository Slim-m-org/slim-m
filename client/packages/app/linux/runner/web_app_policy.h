// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#ifndef RUNNER_WEB_APP_POLICY_H_
#define RUNNER_WEB_APP_POLICY_H_

#include <cmath>
#include <string>

#include "youtube_player_policy.h"

/// What the web app view does with an address, a navigation and a rectangle
/// (decision 0149), free of GTK so scripts/lib/test_linux_runner_logic.py can
/// run it with a plain compiler.
namespace slimm_web_app {

/// An http or https address with a host; the only kind the view opens.
inline bool IsOpenableUrl(const char* uri) {
  if (uri == nullptr) return false;
  const std::string text(uri);
  if (text.compare(0, 4, "http") != 0) return false;
  size_t start = text.size() > 4 && text[4] == 's' ? 5 : 4;
  if (text.compare(start, 3, "://") != 0) return false;
  start += 3;
  return text.size() > start && text[start] != '/' && text[start] != '#';
}

inline std::string WithoutFragment(const char* uri) {
  std::string text(uri == nullptr ? "" : uri);
  const size_t hash = text.find('#');
  return hash == std::string::npos ? text : text.substr(0, hash);
}

/// Whether [uri] is [opened], fragment aside; the ticket sits in the fragment.
inline bool IsOpenedPage(const char* opened, const char* uri) {
  if (opened == nullptr || uri == nullptr) return false;
  return WithoutFragment(opened) == WithoutFragment(uri);
}

/// Whether a main response status means the page did not arrive.
inline bool IsHttpError(unsigned status) { return status >= 400; }

enum class Verdict { kWebKitDefault, kLoad, kIgnore };

/// The main document may only be the opened page; a new window is never
/// opened, and a response for any other main document is refused.
inline Verdict Decide(const char* opened,
                      const slimm_youtube::PolicyFacts& facts) {
  switch (facts.decision_type) {
    case slimm_youtube::kResponse:
      if (!facts.main_frame_main_resource) return Verdict::kWebKitDefault;
      return IsOpenedPage(opened, facts.uri) ? Verdict::kWebKitDefault
                                             : Verdict::kIgnore;
    case slimm_youtube::kNewWindowAction:
      return Verdict::kIgnore;
    case slimm_youtube::kNavigationAction:
      return IsOpenedPage(opened, facts.uri) ? Verdict::kLoad
                                             : Verdict::kIgnore;
    default:
      return Verdict::kWebKitDefault;
  }
}

/// A rectangle in whole logical pixels.
struct Placement {
  int x = 0;
  int y = 0;
  int width = 1;
  int height = 1;
};

constexpr double kLimit = 100000;

/// The smallest whole-pixel rectangle that covers the given one, never empty;
/// anything not finite is a 1x1 corner, so a bad message cannot size the view.
inline Placement PlacementFor(double x, double y, double width, double height) {
  if (!std::isfinite(x) || !std::isfinite(y) || !std::isfinite(width) ||
      !std::isfinite(height)) {
    return Placement();
  }
  auto clamp = [](double v) { return v < -kLimit ? -kLimit : v > kLimit ? kLimit : v; };
  const double left = std::floor(clamp(x));
  const double top = std::floor(clamp(y));
  const double right = std::ceil(clamp(x + width));
  const double bottom = std::ceil(clamp(y + height));
  Placement placed;
  placed.x = static_cast<int>(left);
  placed.y = static_cast<int>(top);
  placed.width = static_cast<int>(right - left < 1 ? 1 : right - left);
  placed.height = static_cast<int>(bottom - top < 1 ? 1 : bottom - top);
  return placed;
}

}  // namespace slimm_web_app

#endif  // RUNNER_WEB_APP_POLICY_H_
