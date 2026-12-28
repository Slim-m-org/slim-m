// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#include "plug_extents_guard.h"

#include <atk/atk.h>

namespace {

GType g_view_type = 0;
gint (*g_count_children)(AtkObject*) = nullptr;

struct Search {
  const char* plug_id;
  AtkObject* found;
};

void FindView(GtkWidget* widget, gpointer data) {
  auto* search = static_cast<Search*>(data);
  if (search->found != nullptr) return;
  if (g_type_is_a(G_OBJECT_TYPE(widget), g_view_type)) {
    AtkObject* accessible = gtk_widget_get_accessible(widget);
    g_autoptr(AtkObject) socket = atk_object_ref_accessible_child(accessible, 0);
    if (socket != nullptr && ATK_IS_SOCKET(socket) &&
        g_strcmp0(ATK_SOCKET(socket)->embedded_plug_id, search->plug_id) == 0) {
      search->found = accessible;
    }
  } else if (GTK_IS_CONTAINER(widget)) {
    gtk_container_forall(GTK_CONTAINER(widget), FindView, data);
  }
}

void GetExtents(AtkComponent* plug, gint* x, gint* y, gint* width, gint* height,
                AtkCoordType coord_type) {
  *x = *y = *width = *height = -1;
  g_autofree gchar* id = atk_plug_get_id(ATK_PLUG(plug));
  if (id == nullptr) return;
  Search search{id, nullptr};
  g_autoptr(GList) windows = gtk_window_list_toplevels();
  for (GList* window = windows; window != nullptr; window = window->next) {
    FindView(GTK_WIDGET(window->data), &search);
  }
  if (search.found == nullptr) return;
  atk_component_get_extents(ATK_COMPONENT(search.found), x, y, width, height, coord_type);
}

void GetPosition(AtkComponent* plug, gint* x, gint* y, AtkCoordType coord_type) {
  atk_component_get_extents(plug, x, y, nullptr, nullptr, coord_type);
}

void GetSize(AtkComponent* plug, gint* width, gint* height) {
  atk_component_get_extents(plug, nullptr, nullptr, width, height, ATK_XY_WINDOW);
}

void AnswerHere(AtkComponentIface* component) {
  component->get_extents = GetExtents;
  component->get_position = GetPosition;
  component->get_size = GetSize;
}

// at-spi2-atk puts its own functions in when the plug is embedded and counts the children right after.
gint CountChildren(AtkObject* plug) {
  AnswerHere(ATK_COMPONENT_GET_IFACE(plug));
  return g_count_children(plug);
}

}  // namespace

void plug_extents_guard_install(GType view_type, GType plug_type) {
  if (!g_type_is_a(plug_type, ATK_TYPE_PLUG)) {
    g_warning("No plug behind this Flutter's view, so check plug_extents_guard.h");
    return;
  }
  g_view_type = view_type;
  auto* plug = ATK_OBJECT_CLASS(g_type_class_ref(plug_type));
  if (plug->get_n_children == CountChildren) return;
  g_count_children = plug->get_n_children;
  plug->get_n_children = CountChildren;
  AnswerHere(static_cast<AtkComponentIface*>(g_type_interface_peek(plug, ATK_TYPE_COMPONENT)));
}
