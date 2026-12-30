// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#include "splash_chrome.h"

void splash_chrome_install(GtkWindow* window, gboolean use_header_bar) {
  gtk_window_set_title(window, "slim-m");
  if (!use_header_bar) {
    gtk_window_set_decorated(window, FALSE);
    return;
  }
  GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
  gtk_header_bar_set_title(header_bar, "slim-m");
  gtk_header_bar_set_show_close_button(header_bar, TRUE);
  gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
}

void splash_chrome_restore(GtkWindow* window) {
  GtkWidget* header_bar = gtk_window_get_titlebar(window);
  if (header_bar != nullptr) {
    gtk_widget_show(header_bar);
  } else {
    gtk_window_set_decorated(window, TRUE);
  }
}
