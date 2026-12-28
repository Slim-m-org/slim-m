// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

/// Run by scripts/lib/test_linux_runner_plug_extents.py under a private Xvfb.
/// View and Plug stand in for FlView and FlViewAccessible. Embed does what
/// at-spi2-atk does to a plug, with a mark where it would wait 25 s for an answer
/// from this same thread.
#include "../plug_extents_guard.h"

#include <atk/atk.h>
#include <gtk/gtk-a11y.h>

#include <cstdio>
#include <cstring>

namespace {

bool g_froze = false;

struct Plug {
  AtkPlug parent;
};
struct PlugClass {
  AtkPlugClass parent;
};
G_DEFINE_TYPE(Plug, plug, ATK_TYPE_PLUG)

gint CountNone(AtkObject*) { return 0; }

void plug_class_init(PlugClass* klass) {
  ATK_OBJECT_CLASS(klass)->get_n_children = CountNone;
}

void plug_init(Plug*) {}

struct ViewAccessible {
  GtkContainerAccessible parent;
  AtkObject* socket;
};
struct ViewAccessibleClass {
  GtkContainerAccessibleClass parent;
};
G_DEFINE_TYPE(ViewAccessible, view_accessible, GTK_TYPE_CONTAINER_ACCESSIBLE)

AtkObject* RefSocket(AtkObject* object, gint index) {
  auto* self = reinterpret_cast<ViewAccessible*>(object);
  return index == 0 ? ATK_OBJECT(g_object_ref(self->socket)) : nullptr;
}

gint CountSocket(AtkObject*) { return 1; }

void view_accessible_class_init(ViewAccessibleClass* klass) {
  ATK_OBJECT_CLASS(klass)->ref_child = RefSocket;
  ATK_OBJECT_CLASS(klass)->get_n_children = CountSocket;
}

void view_accessible_init(ViewAccessible* self) { self->socket = atk_socket_new(); }

struct View {
  GtkEventBox parent;
};
struct ViewClass {
  GtkEventBoxClass parent;
};
G_DEFINE_TYPE(View, view, GTK_TYPE_EVENT_BOX)

void view_class_init(ViewClass* klass) {
  gtk_widget_class_set_accessible_type(GTK_WIDGET_CLASS(klass), view_accessible_get_type());
}

void view_init(View*) {}

gchar* PlugId(AtkPlug* plug) { return g_strdup_printf(":1.7:/plug/%p", static_cast<void*>(plug)); }

void AskOverTheBus(AtkComponent*, gint* x, gint* y, gint* width, gint* height, AtkCoordType) {
  g_froze = true;
  *x = *y = *width = *height = -1;
}

void SizeOverTheBus(AtkComponent*, gint* width, gint* height) {
  g_froze = true;
  *width = *height = -1;
}

void PositionOverTheBus(AtkComponent*, gint* x, gint* y, AtkCoordType) {
  g_froze = true;
  *x = *y = -1;
}

AtkObject* Embed(GtkWidget* view) {
  auto* plug = ATK_OBJECT(g_object_new(plug_get_type(), nullptr));
  g_autofree gchar* id = atk_plug_get_id(ATK_PLUG(plug));
  g_autoptr(AtkObject) socket = atk_object_ref_accessible_child(gtk_widget_get_accessible(view), 0);
  ATK_SOCKET(socket)->embedded_plug_id = g_strdup(id);
  AtkComponentIface* component = ATK_COMPONENT_GET_IFACE(plug);
  component->get_extents = AskOverTheBus;
  component->get_position = PositionOverTheBus;
  component->get_size = SizeOverTheBus;
  atk_object_get_n_accessible_children(plug);
  return plug;
}

GtkWidget* AddView(GtkWidget* window, int left, int top) {
  auto* view = GTK_WIDGET(g_object_new(view_get_type(), nullptr));
  gtk_widget_set_margin_start(view, left);
  gtk_widget_set_margin_top(view, top);
  gtk_container_add(GTK_CONTAINER(window), view);
  gtk_window_set_default_size(GTK_WINDOW(window), 300, 200);
  gtk_widget_show_all(window);
  return view;
}

bool Is(const char* what, AtkObject* plug, int x, int y, int width, int height) {
  int at[6] = {0};
  auto* component = ATK_COMPONENT(plug);
  atk_component_get_extents(component, &at[0], &at[1], &at[2], &at[3], ATK_XY_WINDOW);
  int size[2] = {0};
  component = ATK_COMPONENT(plug);
  ATK_COMPONENT_GET_IFACE(component)->get_size(component, &size[0], &size[1]);
  ATK_COMPONENT_GET_IFACE(component)->get_position(component, &at[4], &at[5], ATK_XY_WINDOW);
  const bool good = at[0] == x && at[1] == y && at[2] == width && at[3] == height &&
                    at[4] == x && at[5] == y && size[0] == width && size[1] == height;
  if (!good) std::fprintf(stderr, "%s: at %d,%d %dx%d\n", what, at[0], at[1], at[2], at[3]);
  return good;
}

}  // namespace

int main(int argc, char** argv) {
  const bool guarded = argc < 2 || std::strcmp(argv[1], "without-the-guard") != 0;
  g_setenv("NO_AT_BRIDGE", "1", TRUE);
  gtk_init(&argc, &argv);
  ATK_PLUG_CLASS(g_type_class_ref(ATK_TYPE_PLUG))->get_object_id = PlugId;
  if (guarded) plug_extents_guard_install(view_get_type(), plug_get_type());

  GtkWidget* window = gtk_window_new(GTK_WINDOW_TOPLEVEL);
  GtkWidget* other = gtk_window_new(GTK_WINDOW_TOPLEVEL);
  GtkWidget* view = AddView(window, 20, 10);
  GtkWidget* second = AddView(other, 0, 40);
  for (int i = 0; i < 200 && gtk_widget_get_allocated_width(second) < 2; ++i) {
    gtk_main_iteration_do(FALSE);
    g_usleep(5000);
  }
  AtkObject* plug = Embed(view);
  AtkObject* second_plug = Embed(second);
  bool good = Is("first window", plug, 20, 10, 280, 190);
  good = Is("second window", second_plug, 0, 40, 300, 160) && good;
  gtk_widget_destroy(other);
  good = Is("closed window", second_plug, -1, -1, -1, -1) && good;
  if (g_froze) std::fprintf(stderr, "asked over the bus\n");
  return good && !g_froze ? 0 : 1;
}
