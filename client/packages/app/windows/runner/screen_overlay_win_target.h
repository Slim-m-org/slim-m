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
};

/// Finds [target] on the desktop; [with_cover] also looks for the windows in front of it.
Placement Locate(const Target& target, bool with_cover);

}  // namespace slimm_overlay

#endif  // RUNNER_SCREEN_OVERLAY_WIN_TARGET_H_
