// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#ifndef RUNNER_POPOUT_FULL_SCREEN_H_
#define RUNNER_POPOUT_FULL_SCREEN_H_

#include <cstdint>

#include "fullscreen_step.h"

/// Free of Windows headers so test/runner_logic_test.cpp can run it anywhere.
/// Why each is needed: docs/window-states.md, "Full screen on Windows".
namespace slimm {

constexpr uint32_t kMinimized = 0x20000000;  // WS_MINIMIZE

/// The engine takes the resize border from a pop-out for as long as it is
/// full screen, and gives it back before it puts the window back.
inline bool PopOutFillsScreen(uint32_t style) {
  return (style & kThickFrame) == 0;
}

/// The style a full screen pop-out gets: without a maximize box as well, or
/// Windows+arrow would snap or maximize it behind the app's back.
inline uint32_t PopOutStyle(uint32_t style) {
  return PopOutFillsScreen(style) ? style & ~kMaximizeBox : style;
}

/// Keeps every move of a full screen pop-out, such as Windows' own when a
/// screen is unplugged, on the whole of `monitor`. Returns whether `step`
/// changed.
inline bool HoldPopOutToMonitor(uint32_t style, const MonitorArea& monitor,
                                WindowStep* step) {
  if (!PopOutFillsScreen(style) || (style & kMinimized) != 0) return false;
  if (!step->moves && !step->sizes) return false;
  const long width = monitor.right - monitor.left;
  const long height = monitor.bottom - monitor.top;
  if (step->moves && step->sizes && step->x == monitor.left &&
      step->y == monitor.top && step->width == width &&
      step->height == height) {
    return false;
  }
  *step = WindowStep{monitor.left, monitor.top, width, height, true, true};
  return true;
}

/// Whether a maximized window hangs over its screen by the frame it does not
/// draw; one that covers exactly the screen is full screen and has no overhang.
inline bool OverhangsMonitor(const MonitorArea& window,
                             const MonitorArea& monitor) {
  return window.left != monitor.left || window.top != monitor.top ||
         window.right != monitor.right || window.bottom != monitor.bottom;
}

}  // namespace slimm

#endif  // RUNNER_POPOUT_FULL_SCREEN_H_
