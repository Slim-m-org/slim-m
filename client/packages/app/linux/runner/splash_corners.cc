// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#include "splash_corners.h"

// AppRadii.window on the Dart side, which rounds the splash itself.
static const char kShadowCss[] =
    "window.slimm-splash decoration { border-radius: 16px; }";

static void restore_theme_corners(GtkWidget* window, gpointer provider) {
  gtk_style_context_remove_class(gtk_widget_get_style_context(window),
                                 "slimm-splash");
  gtk_style_context_remove_provider_for_screen(
      gtk_widget_get_screen(window), GTK_STYLE_PROVIDER(provider));
  g_signal_handlers_disconnect_by_data(window, provider);
}

static void drop_provider(gpointer provider, GClosure*) {
  g_object_unref(provider);
}

gboolean splash_corners_install(GtkWindow* window) {
  GtkWidget* widget = GTK_WIDGET(window);
  GdkScreen* screen = gtk_widget_get_screen(widget);
  GdkVisual* visual = gdk_screen_get_rgba_visual(screen);
  gboolean see_through =
      visual != nullptr && gdk_screen_is_composited(screen);
  // Read by the splash, which must not cut corners out of an opaque window.
  g_setenv("SLIMM_WINDOW_SEE_THROUGH", see_through ? "1" : "0", TRUE);
  if (!see_through) return FALSE;

  gtk_widget_set_visual(widget, visual);
  gtk_widget_set_app_paintable(widget, TRUE);

  GtkCssProvider* provider = gtk_css_provider_new();
  gtk_css_provider_load_from_data(provider, kShadowCss, -1, nullptr);
  gtk_style_context_add_provider_for_screen(screen,
                                            GTK_STYLE_PROVIDER(provider),
                                            GTK_STYLE_PROVIDER_PRIORITY_USER + 1);
  gtk_style_context_add_class(gtk_widget_get_style_context(widget),
                              "slimm-splash");
  g_signal_connect_data(widget, "unmap", G_CALLBACK(restore_theme_corners),
                        provider, drop_provider,
                        static_cast<GConnectFlags>(0));
  return TRUE;
}
