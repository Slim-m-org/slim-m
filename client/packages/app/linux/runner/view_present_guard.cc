// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#include "view_present_guard.h"

namespace {

const char* kRendererType = "FlViewRenderer";
const char* kHeldKey = "slimm-view-present-guard";

struct Held {
  GObject* view;
  GPtrArray* widgets;
};

void OnLastReference(gpointer data, GObject* view, gboolean is_last);

gboolean LetGo(gpointer data) {
  auto* held = static_cast<Held*>(data);
  g_ptr_array_unref(held->widgets);
  g_object_remove_toggle_ref(held->view, OnLastReference, nullptr);
  delete held;
  return G_SOURCE_REMOVE;
}

// Runs on the raster thread when a present outlives the window, and GTK widgets may only be freed on the main thread.
void OnLastReference(gpointer data, GObject* view, gboolean is_last) {
  if (!is_last) return;
  gpointer held = g_object_steal_data(view, kHeldKey);
  if (held != nullptr) g_idle_add(LetGo, held);
}

void HoldTree(GtkWidget* widget, gpointer widgets) {
  g_ptr_array_add(static_cast<GPtrArray*>(widgets), g_object_ref(widget));
  if (GTK_IS_CONTAINER(widget)) {
    gtk_container_forall(GTK_CONTAINER(widget), HoldTree, widgets);
  }
}

bool HoldsRenderer(const GPtrArray* widgets) {
  for (guint i = 0; i < widgets->len; ++i) {
    if (g_str_has_prefix(G_OBJECT_TYPE_NAME(widgets->pdata[i]), kRendererType)) {
      return true;
    }
  }
  return false;
}

gboolean OnParentSet(GSignalInvocationHint* hint, guint n_values,
                     const GValue* values, gpointer view_type) {
  GObject* view = G_OBJECT(g_value_get_object(&values[0]));
  if (!g_type_is_a(G_OBJECT_TYPE(view), GPOINTER_TO_SIZE(view_type)) ||
      gtk_widget_get_parent(GTK_WIDGET(view)) == nullptr ||
      g_object_get_data(view, kHeldKey) != nullptr) {
    return TRUE;
  }
  GPtrArray* widgets = g_ptr_array_new_with_free_func(g_object_unref);
  gtk_container_forall(GTK_CONTAINER(view), HoldTree, widgets);
  if (!HoldsRenderer(widgets)) {
    g_warning("No %s inside %s: this Flutter is built differently, so check view_present_guard.h",
              kRendererType, G_OBJECT_TYPE_NAME(view));
  }
  g_object_set_data(view, kHeldKey, new Held{view, widgets});
  g_object_add_toggle_ref(view, OnLastReference, nullptr);
  return TRUE;
}

}  // namespace

void view_present_guard_install(GType view_type) {
  // g_signal_lookup only finds the signals of a class that has been loaded.
  g_type_class_unref(g_type_class_ref(GTK_TYPE_WIDGET));
  g_signal_add_emission_hook(g_signal_lookup("parent-set", GTK_TYPE_WIDGET), 0,
                             OnParentSet, GSIZE_TO_POINTER(view_type), nullptr);
}
