// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#ifndef RUNNER_FULLSCREEN_STEP_H_
#define RUNNER_FULLSCREEN_STEP_H_

#include <cstdint>

/// Free of Windows headers so test/runner_logic_test.cpp can run it anywhere.
namespace slimm {

/// Where a window is being put; a part it does not change is false.
struct WindowStep {
  long x = 0;
  long y = 0;
  long width = 0;
  long height = 0;
  bool moves = false;
  bool sizes = false;
};

struct MonitorArea {
  long left = 0;
  long top = 0;
  long right = 0;
  long bottom = 0;
};

constexpr uint32_t kThickFrame = 0x00040000;   // WS_THICKFRAME
constexpr uint32_t kMaximizeBox = 0x00010000;  // WS_MAXIMIZEBOX

/// Turns window_manager's full screen move, which keeps the old size, into one
/// that takes the monitor's size too. Why: docs/window-states.md, "Full screen
/// on Windows". Returns whether `step` changed.
inline bool SizeFullScreenMove(uint32_t style, const MonitorArea& monitor,
                               WindowStep* step) {
  // Only window_manager's full screen takes both bits away; the splash keeps its maximize box.
  if ((style & (kThickFrame | kMaximizeBox)) != 0) return false;
  if (!step->moves || step->sizes) return false;
  if (step->x != monitor.left || step->y != monitor.top) return false;
  step->width = monitor.right - monitor.left;
  step->height = monitor.bottom - monitor.top;
  step->sizes = true;
  return true;
}

}  // namespace slimm

#endif  // RUNNER_FULLSCREEN_STEP_H_
