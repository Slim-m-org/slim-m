// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#ifndef RUNNER_VIEW_PRESENT_GUARD_H_
#define RUNNER_VIEW_PRESENT_GUARD_H_

#include <gtk/gtk.h>

/// Keeps the widgets inside every [view_type] (FlView) alive until the last
/// reference to the view itself is gone, and drops both on the main thread.
/// Flutter 3.47's raster thread holds the FlView while it presents, but not the
/// FlViewRenderer inside it, so closing a pop-out freed that mid-present. Drop
/// this once the pinned Flutter's fl_view_finalize releases the renderer, as its
/// master branch already does.
void view_present_guard_install(GType view_type);

#endif  // RUNNER_VIEW_PRESENT_GUARD_H_
