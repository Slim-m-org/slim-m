// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#ifndef RUNNER_SCREEN_OVERLAY_WIN_TARGET_H_
#define RUNNER_SCREEN_OVERLAY_WIN_TARGET_H_

#include <windows.h>

#include <vector>

#include "screen_overlay_share_area.h"

namespace slimm_overlay {

/// What the drawing overlay follows: one window, or every shared window of a process. Neither when it covers a monitor.
struct Target {
  HWND window = nullptr;
  DWORD process = 0;

  bool set() const { return window != nullptr || process != 0; }
};

/// Where the target is now.
struct Placement {
  /// The captured picture in screen pixels, empty while the target is minimized, hidden or gone.
  Box area;
  /// The parts of it another window covers, in screen pixels.
  std::vector<Box> covered;
  /// Whether a shared window lies above the overlay, as one that is always on top can.
  bool above_overlay = false;
};

/// Finds [target] on the desktop.
///
/// [overlay] is the window that shows marks now: with one, the windows in front of the target are looked for too.
Placement Locate(const Target& target, HWND overlay = nullptr);

}  // namespace slimm_overlay

#endif  // RUNNER_SCREEN_OVERLAY_WIN_TARGET_H_
