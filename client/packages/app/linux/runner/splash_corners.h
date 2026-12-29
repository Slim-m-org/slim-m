// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#ifndef FLUTTER_SPLASH_CORNERS_H_
#define FLUTTER_SPLASH_CORNERS_H_

#include <gtk/gtk.h>

/// Readies the not yet realized window for the splash's rounded corners and returns whether it can be seen through.
/// GTK's own shadow is rounded to match until the window is first hidden, which is the handoff to the real window.
gboolean splash_corners_install(GtkWindow* window);

#endif  // FLUTTER_SPLASH_CORNERS_H_
