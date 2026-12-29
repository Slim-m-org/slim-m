// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#ifndef FLUTTER_SPLASH_CHROME_H_
#define FLUTTER_SPLASH_CHROME_H_

#include <gtk/gtk.h>

/// Makes the not yet shown window born bare, as the splash wants it: Dart draws its own title bar from then on.
/// With [use_header_bar] the header bar is installed but left hidden, which keeps GTK's shadow.
void splash_chrome_install(GtkWindow* window, gboolean use_header_bar);

/// Gives the window the system's title bar back, for a startup that never got as far as drawing one.
void splash_chrome_restore(GtkWindow* window);

#endif  // FLUTTER_SPLASH_CHROME_H_
