// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

/// Run by scripts/lib/test_linux_runner_draw_guard.py under a private Xvfb.
/// A drawing area plays FlView: its draw closes windows half way through, as a
/// Flutter task that runs while the engine waits for a frame does.
#include <gtk/gtk.h>

#include <cstdio>
#include <initializer_list>

#include "../draw_destroy_guard.h"

namespace {

int g_failures = 0;

#define CHECK(condition)                                                   \
  do {                                                                     \
    if (!(condition)) {                                                    \
      std::fprintf(stderr, "%s:%d: %s\n", __FILE__, __LINE__, #condition); \
      ++g_failures;                                                        \
    }                                                                      \
  } while (0)

struct Window {
  GtkWidget* window = nullptr;
  GtkWidget* overlay = nullptr;
  GtkWidget* closes_in_draw = nullptr;
  GtkWidget* drawn_before_the_close = nullptr;
  bool runs_main_loop_in_draw = false;
  int draws = 0;
  int freed = 0;
};

int g_criticals = 0;

void OnCritical(const char* domain, GLogLevelFlags level, const char* message,
                gpointer data) {
  std::fprintf(stderr, "%s: %s\n", domain, message);
  ++g_criticals;
}

void OnFreed(gpointer data) { ++static_cast<Window*>(data)->freed; }

// Flutter's tasks run at this priority, and a closed window must be gone before the next of them.
gboolean ExpectFreed(gpointer data) {
  CHECK(static_cast<Window*>(data)->freed == 1);
  return G_SOURCE_REMOVE;
}

gboolean Draw(GtkWidget* view, cairo_t* cr, gpointer data) {
  auto* w = static_cast<Window*>(data);
  ++w->draws;
  GtkWidget* closing = w->closes_in_draw;
  if (closing == nullptr) return TRUE;
  w->closes_in_draw = nullptr;
  g_autoptr(GdkWindow) drawn = GDK_WINDOW(g_object_ref(gtk_widget_get_window(view)));
  g_autoptr(GObject) kept = G_OBJECT(g_object_ref(closing));
  if (closing == w->window && !w->runs_main_loop_in_draw) {
    g_idle_add_full(G_PRIORITY_DEFAULT, ExpectFreed, w, nullptr);
  }
  if (w->drawn_before_the_close != nullptr) {
    gtk_widget_draw(w->drawn_before_the_close, cr);
  }
  // Dart closes a window with GTK's own call, twice at worst; the runner closes a webview with the guard's.
  const auto close =
      GTK_IS_WINDOW(closing) ? gtk_widget_destroy : draw_destroy_guard_destroy;
  close(closing);
  close(closing);
  if (w->runs_main_loop_in_draw) {
    for (int i = 0; i < 20; ++i) gtk_main_iteration_do(FALSE);
  }
  CHECK(gtk_widget_get_realized(closing));
  CHECK(!gdk_window_is_destroyed(drawn));
  CHECK(gtk_widget_get_window(view) == drawn);
  if (GTK_IS_APPLICATION_WINDOW(closing)) {
    CHECK(g_action_group_has_action(G_ACTION_GROUP(closing), "kept"));
  }
  return TRUE;
}

void Open(Window* w, GtkWidget* window) {
  w->window = window;
  GtkWidget* view = gtk_drawing_area_new();
  g_signal_connect(view, "draw", G_CALLBACK(Draw), w);
  // The runner's own layout: FlView in an overlay, with a webview floating over it.
  w->overlay = gtk_overlay_new();
  gtk_container_add(GTK_CONTAINER(w->overlay), view);
  gtk_container_add(GTK_CONTAINER(window), w->overlay);
  g_object_set_data_full(G_OBJECT(window), "freed", w, OnFreed);
  gtk_widget_show_all(window);
  while (w->draws == 0) gtk_main_iteration();
}

GtkWidget* Toplevel() { return gtk_window_new(GTK_WINDOW_TOPLEVEL); }

GtkWidget* ApplicationWindow(GtkApplication* app) {
  GtkWidget* window = gtk_application_window_new(app);
  g_autoptr(GSimpleAction) kept = g_simple_action_new("kept", nullptr);
  g_action_map_add_action(G_ACTION_MAP(window), G_ACTION(kept));
  return window;
}

void RedrawUntilFreed(Window* drawn, Window* closed) {
  const int before = drawn->draws;
  gtk_widget_queue_draw(drawn->window);
  while (drawn->draws == before) gtk_main_iteration();
  for (int i = 0; closed->freed == 0 && i < 50; ++i) gtk_main_iteration_do(FALSE);
  while (gtk_events_pending()) gtk_main_iteration();
}

void AWindowClosedInItsOwnDrawGoesOnceTheDrawIsOver(GtkWidget* window,
                                                    bool main_loop_in_draw) {
  Window w;
  Open(&w, window);
  w.closes_in_draw = window;
  w.runs_main_loop_in_draw = main_loop_in_draw;
  const int before = w.draws;
  RedrawUntilFreed(&w, &w);
  CHECK(w.freed == 1);
  CHECK(w.draws == before + 1);
}

void AWindowClosedAfterADrawInsideItsDrawGoesOnceBothAreOver() {
  Window outer, inner;
  Open(&inner, Toplevel());
  Open(&outer, Toplevel());
  outer.drawn_before_the_close = inner.window;
  outer.closes_in_draw = outer.window;
  RedrawUntilFreed(&outer, &outer);
  CHECK(outer.freed == 1);
  gtk_widget_destroy(inner.window);
}

void AWindowClosedInAnothersDrawGoesOnceTheDrawIsOver() {
  Window drawn, closed;
  Open(&drawn, Toplevel());
  Open(&closed, Toplevel());
  drawn.closes_in_draw = closed.window;
  RedrawUntilFreed(&drawn, &closed);
  CHECK(closed.freed == 1);
  CHECK(drawn.freed == 0);
  gtk_widget_destroy(drawn.window);
  CHECK(drawn.freed == 1);
}

void AWebviewClosedInItsWindowsDrawGoesOnceTheDrawIsOver() {
  Window w, webview;
  Open(&w, Toplevel());
  webview.window = gtk_event_box_new();
  g_object_set_data_full(G_OBJECT(webview.window), "freed", &webview, OnFreed);
  gtk_overlay_add_overlay(GTK_OVERLAY(w.overlay), webview.window);
  gtk_widget_show(webview.window);
  while (gtk_events_pending()) gtk_main_iteration();
  w.closes_in_draw = webview.window;
  RedrawUntilFreed(&w, &webview);
  CHECK(webview.freed == 1);
  CHECK(w.freed == 0);
  gtk_widget_destroy(w.window);
}

void AWebviewClosedOutsideADrawGoesAtOnce() {
  Window w, webview;
  Open(&w, Toplevel());
  webview.window = gtk_event_box_new();
  g_object_set_data_full(G_OBJECT(webview.window), "freed", &webview, OnFreed);
  gtk_overlay_add_overlay(GTK_OVERLAY(w.overlay), webview.window);
  draw_destroy_guard_destroy(webview.window);
  CHECK(webview.freed == 1);
  gtk_widget_destroy(w.window);
}

void AWindowClosedOutsideADrawGoesAtOnce(GtkWidget* window) {
  Window w;
  Open(&w, window);
  gtk_widget_destroy(window);
  CHECK(w.freed == 1);
}

}  // namespace

int main(int argc, char** argv) {
  gtk_init(&argc, &argv);
  for (const char* domain : {"Gtk", "Gdk", "GLib-GObject"}) {
    g_log_set_handler(domain, G_LOG_LEVEL_CRITICAL, OnCritical, nullptr);
  }
  if (argc < 2) draw_destroy_guard_install();
  AWindowClosedInItsOwnDrawGoesOnceTheDrawIsOver(Toplevel(), false);
  AWindowClosedInItsOwnDrawGoesOnceTheDrawIsOver(Toplevel(), true);
  g_autoptr(GtkApplication) app =
      gtk_application_new("space.slimm.draw_guard_test", G_APPLICATION_NON_UNIQUE);
  g_application_register(G_APPLICATION(app), nullptr, nullptr);
  AWindowClosedInItsOwnDrawGoesOnceTheDrawIsOver(ApplicationWindow(app),
                                                 false);
  AWindowClosedAfterADrawInsideItsDrawGoesOnceBothAreOver();
  AWindowClosedInAnothersDrawGoesOnceTheDrawIsOver();
  AWindowClosedOutsideADrawGoesAtOnce(Toplevel());
  AWindowClosedOutsideADrawGoesAtOnce(ApplicationWindow(app));
  AWebviewClosedInItsWindowsDrawGoesOnceTheDrawIsOver();
  AWebviewClosedOutsideADrawGoesAtOnce();
  CHECK(g_criticals == 0);
  if (g_failures == 0) std::printf("draw_destroy_guard_test: ok\n");
  return g_failures == 0 ? 0 : 1;
}
