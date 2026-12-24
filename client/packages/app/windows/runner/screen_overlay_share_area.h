// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#ifndef RUNNER_SCREEN_OVERLAY_SHARE_AREA_H_
#define RUNNER_SCREEN_OVERLAY_SHARE_AREA_H_

#include <algorithm>
#include <vector>

/// Where a shared window or application is on the desktop (decision 0117), kept
/// free of Windows headers so test/share_area_test.cpp can run anywhere.
namespace slimm_overlay {

struct Box {
  long left = 0;
  long top = 0;
  long right = 0;
  long bottom = 0;

  bool empty() const { return right <= left || bottom <= top; }
  bool operator==(const Box& o) const {
    return left == o.left && top == o.top && right == o.right && bottom == o.bottom;
  }
};

/// One window on the desktop, and whether the share shows it.
struct DesktopWindow {
  Box box;
  bool shared = false;
};

/// The smallest frame an application share sends (kAppOutputMin* in the flutter_webrtc fork).
constexpr long kMinShareWidth = 320;
constexpr long kMinShareHeight = 180;

inline Box Intersect(const Box& a, const Box& b) {
  return Box{std::max(a.left, b.left), std::max(a.top, b.top),
             std::min(a.right, b.right), std::min(a.bottom, b.bottom)};
}

/// The parts of [boxes] outside [cut].
inline std::vector<Box> Subtract(const std::vector<Box>& boxes, const Box& cut) {
  std::vector<Box> left_over;
  for (const Box& b : boxes) {
    const Box in = Intersect(b, cut);
    if (in.empty()) {
      left_over.push_back(b);
      continue;
    }
    for (const Box& part : {Box{b.left, b.top, b.right, in.top},
                            Box{b.left, in.bottom, b.right, b.bottom},
                            Box{b.left, in.top, in.left, in.bottom},
                            Box{in.right, in.top, b.right, in.bottom}}) {
      if (!part.empty()) left_over.push_back(part);
    }
  }
  return left_over;
}

/// Spaces out the raising of the overlay above a shared window that keeps itself on top, so the two never fight.
class RaisePace {
 public:
  /// Whether to raise now, at [now_ms] of a clock that only goes forward.
  bool Allow(unsigned long long now_ms) {
    if (raised_ && now_ms - last_ms_ < kRaiseEveryMs) return false;
    raised_ = true;
    last_ms_ = now_ms;
    return true;
  }

 private:
  static constexpr unsigned long long kRaiseEveryMs = 1000;
  bool raised_ = false;
  unsigned long long last_ms_ = 0;
};

/// The box around every shared window, empty when there is none.
inline Box SharedBounds(const std::vector<DesktopWindow>& windows) {
  Box all;
  for (const DesktopWindow& w : windows) {
    if (!w.shared || w.box.empty()) continue;
    all = all.empty() ? w.box
                      : Box{std::min(all.left, w.box.left), std::min(all.top, w.box.top),
                            std::max(all.right, w.box.right), std::max(all.bottom, w.box.bottom)};
  }
  return all;
}

/// What a frame of an application share covers: a small one is sent centred on black bars.
inline Box WithShareBars(const Box& shown) {
  if (shown.empty()) return shown;
  const long width = std::max(kMinShareWidth, shown.right - shown.left);
  const long height = std::max(kMinShareHeight, shown.bottom - shown.top);
  const long left = shown.left - (width - (shown.right - shown.left)) / 2;
  const long top = shown.top - (height - (shown.bottom - shown.top)) / 2;
  return Box{left, top, left + width, top + height};
}

/// The parts of the shared windows that another window covers; [windows] runs from front to back.
inline std::vector<Box> CoveredParts(const std::vector<DesktopWindow>& windows) {
  std::vector<Box> covered;
  std::vector<Box> others;
  std::vector<Box> shared;
  for (const DesktopWindow& w : windows) {
    if (w.box.empty()) continue;
    if (!w.shared) {
      others.push_back(w.box);
      continue;
    }
    std::vector<Box> parts{w.box};
    for (const Box& front : shared) parts = Subtract(parts, front);
    for (const Box& part : parts) {
      for (const Box& other : others) {
        const Box hidden = Intersect(part, other);
        if (!hidden.empty()) covered.push_back(hidden);
      }
    }
    shared.push_back(w.box);
  }
  return covered;
}

}  // namespace slimm_overlay

#endif  // RUNNER_SCREEN_OVERLAY_SHARE_AREA_H_
