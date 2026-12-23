// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#include "draw_destroy_guard.h"

namespace {

int g_draws = 0;
GList* g_waiting = nullptr;

gboolean DestroyWaiting(gpointer data) {
  GList* widgets = g_steal_pointer(&g_waiting);
  for (GList* at = widgets; at != nullptr; at = at->next) {
    draw_destroy_guard_destroy(GTK_WIDGET(at->data));
  }
  g_list_free_full(widgets, g_object_unref);
  return G_SOURCE_REMOVE;
}

void PutOff(gpointer widget) {
  g_waiting = g_list_append(g_waiting, g_object_ref(widget));
}

/// Wraps the two class functions a window is drawn and destroyed through, which
/// every caller reaches: Dart, the plugins, and GTK itself.
template <GType (*window_type)()>
struct Wrapped {
  static inline gboolean (*draw)(GtkWidget*, cairo_t*) = nullptr;
  static inline void (*dispose)(GObject*) = nullptr;

  static gboolean Draw(GtkWidget* window, cairo_t* cr) {
    ++g_draws;
    const gboolean handled = draw(window, cr);
    if (--g_draws == 0 && g_waiting != nullptr) {
      // Ahead of the next frame, so a closed window is never drawn again.
      g_idle_add_full(G_PRIORITY_HIGH, DestroyWaiting, nullptr, nullptr);
    }
    return handled;
  }

  static void Dispose(GObject* window) {
    if (g_draws == 0) {
      dispose(window);
    } else {
      PutOff(window);
    }
  }

  static void Install() {
    gpointer window_class = g_type_class_ref(window_type());
    draw = GTK_WIDGET_CLASS(window_class)->draw;
    GTK_WIDGET_CLASS(window_class)->draw = Draw;
    dispose = G_OBJECT_CLASS(window_class)->dispose;
    G_OBJECT_CLASS(window_class)->dispose = Dispose;
  }
};

}  // namespace

void draw_destroy_guard_install() {
  Wrapped<gtk_window_get_type>::Install();
  // It frees parts of its own before GtkWindow's dispose runs, so it needs its own wrap.
  Wrapped<gtk_application_window_get_type>::Install();
}

void draw_destroy_guard_destroy(GtkWidget* widget) {
  if (g_draws == 0) {
    gtk_widget_destroy(widget);
  } else {
    PutOff(widget);
  }
}

bool draw_destroy_guard_drawing() { return g_draws > 0; }
