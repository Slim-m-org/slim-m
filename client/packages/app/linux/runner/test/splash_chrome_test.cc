// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

/// Run by scripts/lib/test_linux_runner_splash_corners.py under a private weston.
#include "../splash_chrome.h"

#include <cstdio>

namespace {

int g_failures = 0;

void Expect(bool ok, const char* what) {
  if (!ok) {
    std::fprintf(stderr, "failed: %s\n", what);
    g_failures++;
  }
}

void Settle() {
  for (int i = 0; i < 50; i++) {
    while (gtk_events_pending()) gtk_main_iteration();
    g_usleep(2000);
  }
}

GtkWidget* Born(gboolean use_header_bar) {
  GtkWidget* window = gtk_window_new(GTK_WINDOW_TOPLEVEL);
  splash_chrome_install(GTK_WINDOW(window), use_header_bar);
  gtk_window_set_default_size(GTK_WINDOW(window), 360, 260);
  GtkWidget* content = gtk_drawing_area_new();
  gtk_widget_show(content);
  gtk_container_add(GTK_CONTAINER(window), content);
  gtk_widget_show(window);
  Settle();
  Expect(gtk_widget_get_allocated_width(content) == 360, "splash width");
  Expect(gtk_widget_get_allocated_height(content) == 260, "splash height");
  return window;
}

}  // namespace

int main(int argc, char** argv) {
  gtk_init(&argc, &argv);

  GtkWidget* window = Born(TRUE);
  GtkWidget* header_bar = gtk_window_get_titlebar(GTK_WINDOW(window));
  Expect(header_bar != nullptr, "a header bar to fall back on");
  Expect(!gtk_widget_get_visible(header_bar), "born without the header bar");
  splash_chrome_restore(GTK_WINDOW(window));
  Expect(gtk_widget_get_visible(header_bar), "the header bar comes back");
  gtk_widget_destroy(window);

  window = Born(FALSE);
  Expect(!gtk_window_get_decorated(GTK_WINDOW(window)), "born undecorated");
  splash_chrome_restore(GTK_WINDOW(window));
  Expect(gtk_window_get_decorated(GTK_WINDOW(window)), "decorations come back");
  gtk_widget_destroy(window);

  return g_failures == 0 ? 0 : 1;
}
