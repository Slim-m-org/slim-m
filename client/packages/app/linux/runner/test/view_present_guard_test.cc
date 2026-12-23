// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

/// Run by scripts/lib/test_linux_runner_view_guard.py under a private Xvfb.
/// A stand-in for FlView (a box around an event box around a drawing area) is
/// closed while a thread plays Flutter's raster thread: like the engine, it
/// holds a reference to the view for its present and none to the widgets inside.
#include <gtk/gtk.h>

#include <cstdio>

#include "../view_present_guard.h"

namespace {

int g_failures = 0;

#define CHECK(condition)                                                   \
  do {                                                                     \
    if (!(condition)) {                                                    \
      std::fprintf(stderr, "%s:%d: %s\n", __FILE__, __LINE__, #condition); \
      ++g_failures;                                                        \
    }                                                                      \
  } while (0)

typedef GtkBox StandInView;
typedef GtkBoxClass StandInViewClass;
G_DEFINE_TYPE(StandInView, stand_in_view, GTK_TYPE_BOX)
void stand_in_view_class_init(StandInViewClass* klass) {}
void stand_in_view_init(StandInView* self) {}

// The guard looks for the engine's widget by the start of its type's name.
typedef GtkDrawingArea FlViewRendererStandIn;
typedef GtkDrawingAreaClass FlViewRendererStandInClass;
G_DEFINE_TYPE(FlViewRendererStandIn, fl_view_renderer_stand_in, GTK_TYPE_DRAWING_AREA)
void fl_view_renderer_stand_in_class_init(FlViewRendererStandInClass* klass) {}
void fl_view_renderer_stand_in_init(FlViewRendererStandIn* self) {}

int g_warnings = 0;

void OnWarning(const char* domain, GLogLevelFlags level, const char* message,
               gpointer data) {
  ++g_warnings;
}

GThread* g_main_thread = nullptr;

struct Freed {
  gint count = 0;
  gint off_main_thread = 0;
};

void OnFreed(gpointer data) {
  auto* freed = static_cast<Freed*>(data);
  g_atomic_int_inc(&freed->count);
  if (g_thread_self() != g_main_thread) {
    g_atomic_int_inc(&freed->off_main_thread);
  }
}

struct Window {
  GtkWidget* window;
  GtkWidget* view;
};

void Settle() {
  while (gtk_events_pending()) gtk_main_iteration();
}

// Object data is only dropped as an object is finalized, which a forced dispose does not do.
Window Open(Freed* view_freed, Freed* renderer_freed) {
  Window w;
  w.window = gtk_window_new(GTK_WINDOW_TOPLEVEL);
  w.view = GTK_WIDGET(g_object_new(stand_in_view_get_type(), nullptr));
  GtkWidget* event_box = gtk_event_box_new();
  GtkWidget* renderer = GTK_WIDGET(
      g_object_new(fl_view_renderer_stand_in_get_type(), nullptr));
  gtk_container_add(GTK_CONTAINER(event_box), renderer);
  gtk_container_add(GTK_CONTAINER(w.view), event_box);
  g_object_set_data_full(G_OBJECT(w.view), "freed", view_freed, OnFreed);
  g_object_set_data_full(G_OBJECT(renderer), "freed", renderer_freed, OnFreed);
  gtk_container_add(GTK_CONTAINER(w.window), w.view);
  gtk_widget_show_all(w.window);
  Settle();
  return w;
}

struct Present {
  GObject* view;
  GAsyncQueue* may_end;
};

gpointer RunPresent(gpointer data) {
  auto* present = static_cast<Present*>(data);
  g_async_queue_pop(present->may_end);
  g_object_unref(present->view);
  return nullptr;
}

void AClosedWindowKeepsItsRendererUntilThePresentEnds() {
  Freed view, renderer, window;
  Window w = Open(&view, &renderer);
  g_object_set_data_full(G_OBJECT(w.window), "freed", &window, OnFreed);
  Present present = {G_OBJECT(g_object_ref(w.view)), g_async_queue_new()};
  GThread* raster = g_thread_new("raster", RunPresent, &present);

  gtk_widget_destroy(w.window);
  Settle();
  CHECK(window.count == 1);
  CHECK(renderer.count == 0);

  g_async_queue_push(present.may_end, &present);
  g_thread_join(raster);
  Settle();
  CHECK(renderer.count == 1);
  CHECK(view.count == 1);
  CHECK(renderer.off_main_thread == 0);
  CHECK(view.off_main_thread == 0);
  g_async_queue_unref(present.may_end);
}

void ManyClosesLeaveNothingBehind() {
  constexpr int kWindows = 50;
  Freed view, renderer;
  Window windows[kWindows];
  for (Window& w : windows) w = Open(&view, &renderer);
  CHECK(renderer.count == 0);
  for (Window& w : windows) gtk_widget_destroy(w.window);
  Settle();
  CHECK(renderer.count == kWindows);
  CHECK(view.count == kWindows);
}

void AViewThatMovesToAnotherWindowIsStillFreedOnce() {
  Freed view, renderer;
  Window w = Open(&view, &renderer);
  GtkWidget* other = gtk_window_new(GTK_WINDOW_TOPLEVEL);
  g_object_ref(w.view);
  gtk_container_remove(GTK_CONTAINER(w.window), w.view);
  gtk_container_add(GTK_CONTAINER(other), w.view);
  g_object_unref(w.view);
  gtk_widget_destroy(w.window);
  Settle();
  CHECK(renderer.count == 0);
  gtk_widget_destroy(other);
  Settle();
  CHECK(renderer.count == 1);
  CHECK(view.count == 1);
}

void AViewWithoutARendererIsReported() {
  CHECK(g_warnings == 0);
  GtkWidget* window = gtk_window_new(GTK_WINDOW_TOPLEVEL);
  GtkWidget* view = GTK_WIDGET(g_object_new(stand_in_view_get_type(), nullptr));
  gtk_container_add(GTK_CONTAINER(view), gtk_drawing_area_new());
  gtk_container_add(GTK_CONTAINER(window), view);
  CHECK(g_warnings == 1);
  gtk_widget_destroy(window);
}

}  // namespace

int main(int argc, char** argv) {
  gtk_init(&argc, &argv);
  g_main_thread = g_thread_self();
  g_log_set_handler(nullptr, G_LOG_LEVEL_WARNING, OnWarning, nullptr);
  if (argc < 2) view_present_guard_install(stand_in_view_get_type());
  AClosedWindowKeepsItsRendererUntilThePresentEnds();
  ManyClosesLeaveNothingBehind();
  AViewThatMovesToAnotherWindowIsStillFreedOnce();
  AViewWithoutARendererIsReported();
  if (g_failures == 0) std::printf("view_present_guard_test: ok\n");
  return g_failures == 0 ? 0 : 1;
}
