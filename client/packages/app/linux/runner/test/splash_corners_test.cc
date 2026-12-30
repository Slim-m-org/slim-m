// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

/// Run by scripts/lib/test_linux_runner_splash_corners.py under a private weston and Xvfb.
/// The argument says whether the display in use can see through a window.
#include "../splash_corners.h"

#include <cstdio>
#include <cstring>

namespace {

int g_failures = 0;

void Expect(bool ok, const char* what) {
  if (!ok) {
    std::fprintf(stderr, "failed: %s\n", what);
    g_failures++;
  }
}

bool Marked(GtkWidget* window) {
  return gtk_style_context_has_class(gtk_widget_get_style_context(window),
                                     "slimm-splash");
}

void Settle() {
  for (int i = 0; i < 50; i++) {
    while (gtk_events_pending()) gtk_main_iteration();
    g_usleep(2000);
  }
}

}  // namespace

int main(int argc, char** argv) {
  gtk_init(&argc, &argv);
  const bool see_through = argc > 1 && std::strcmp(argv[1], "see-through") == 0;
  GtkWidget* window = gtk_window_new(GTK_WINDOW_TOPLEVEL);

  Expect(splash_corners_install(GTK_WINDOW(window)) == see_through,
         "see-through answer");
  Expect(g_strcmp0(g_getenv("SLIMM_WINDOW_SEE_THROUGH"),
                   see_through ? "1" : "0") == 0,
         "the word for Dart");
  Expect(Marked(window) == see_through, "the splash mark");

  gtk_widget_show(window);
  Settle();
  Expect(Marked(window) == see_through, "kept while the splash is up");

  gtk_widget_hide(window);
  gtk_widget_show(window);
  Settle();
  Expect(!Marked(window), "gone once the window was hidden");

  gtk_widget_destroy(window);
  return g_failures == 0 ? 0 : 1;
}
