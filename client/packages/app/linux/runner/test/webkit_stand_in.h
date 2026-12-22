// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#ifndef RUNNER_TEST_WEBKIT_STAND_IN_H_
#define RUNNER_TEST_WEBKIT_STAND_IN_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

#include <cstdio>
#include <initializer_list>

#include "../webkit_loader.h"

/// Plays WebKitGTK for the two webview channels, since CI has none installed. A
/// web view is a drawing area with the properties and signals the channels use.
inline int g_failures = 0;

#define CHECK(condition)                                                   \
  do {                                                                     \
    if (!(condition)) {                                                    \
      std::fprintf(stderr, "%s:%d: %s\n", __FILE__, __LINE__, #condition); \
      ++g_failures;                                                        \
    }                                                                      \
  } while (0)

namespace {

void IgnoreProperty(GObject* object, guint id, const GValue* value,
                    GParamSpec* spec) {}

void AddProperties(GObjectClass* klass, GType type,
                   std::initializer_list<const char*> names) {
  static guint id = 0;
  klass->set_property = IgnoreProperty;
  for (const char* name : names) {
    GParamSpec* spec =
        type == G_TYPE_BOOLEAN
            ? g_param_spec_boolean(name, nullptr, nullptr, FALSE, G_PARAM_WRITABLE)
            : g_param_spec_object(name, nullptr, nullptr, type, G_PARAM_WRITABLE);
    g_object_class_install_property(klass, ++id, spec);
  }
}

void AddSignals(GObjectClass* klass, std::initializer_list<const char*> names) {
  for (const char* name : names) {
    g_signal_new(name, G_TYPE_FROM_CLASS(klass), G_SIGNAL_RUN_LAST, 0, nullptr,
                 nullptr, nullptr, G_TYPE_NONE, 0);
  }
}

typedef GObject StandInSettings;
typedef GObjectClass StandInSettingsClass;
G_DEFINE_TYPE(StandInSettings, stand_in_settings, G_TYPE_OBJECT)
void stand_in_settings_class_init(StandInSettingsClass* klass) {
  AddProperties(klass, G_TYPE_BOOLEAN,
                {"media-playback-requires-user-gesture", "enable-fullscreen",
                 "enable-developer-extras"});
}
void stand_in_settings_init(StandInSettings* self) {}

typedef GObject StandInManager;
typedef GObjectClass StandInManagerClass;
G_DEFINE_TYPE(StandInManager, stand_in_manager, G_TYPE_OBJECT)
void stand_in_manager_class_init(StandInManagerClass* klass) {
  g_signal_new("script-message-received", G_TYPE_FROM_CLASS(klass),
               static_cast<GSignalFlags>(G_SIGNAL_RUN_LAST | G_SIGNAL_DETAILED),
               0, nullptr, nullptr, nullptr, G_TYPE_NONE, 0);
}
void stand_in_manager_init(StandInManager* self) {}

typedef GtkDrawingArea StandInWebView;
typedef GtkDrawingAreaClass StandInWebViewClass;
G_DEFINE_TYPE(StandInWebView, stand_in_web_view, GTK_TYPE_DRAWING_AREA)
void stand_in_web_view_class_init(StandInWebViewClass* klass) {
  GObjectClass* object_class = G_OBJECT_CLASS(klass);
  AddProperties(object_class, G_TYPE_BOOLEAN, {"is-ephemeral"});
  AddProperties(object_class, G_TYPE_OBJECT,
                {"user-content-manager", "website-policies"});
  AddSignals(object_class,
             {"enter-fullscreen", "leave-fullscreen", "web-process-terminated",
              "decide-policy", "permission-request", "context-menu",
              "load-changed", "load-failed", "close"});
}
void stand_in_web_view_init(StandInWebView* self) {}

/// The app's window: a drawing area for FlView, in the overlay the webviews join.
struct MainWindow {
  GtkWidget* window = gtk_window_new(GTK_WINDOW_TOPLEVEL);
  GtkWidget* overlay = gtk_overlay_new();
  GtkWidget* flutter = gtk_drawing_area_new();
  void (*in_draw)() = nullptr;

  MainWindow() {
    gtk_container_add(GTK_CONTAINER(overlay), flutter);
    gtk_container_add(GTK_CONTAINER(window), overlay);
    g_signal_connect(flutter, "draw", G_CALLBACK(Draw), this);
    gtk_widget_show_all(window);
    Settle();
  }

  static gboolean Draw(GtkWidget* view, cairo_t* cr, gpointer data) {
    auto* self = static_cast<MainWindow*>(data);
    void (*run)() = self->in_draw;
    self->in_draw = nullptr;
    if (run != nullptr) run();
    return TRUE;
  }

  void RunInADraw(void (*run)()) {
    in_draw = run;
    gtk_widget_queue_draw(window);
    while (in_draw != nullptr) gtk_main_iteration();
    Settle();
  }

  static void Settle() {
    while (gtk_events_pending()) gtk_main_iteration();
  }
};

}  // namespace

namespace slimm_webkit {

const Api* Load() {
  static const Api api = [] {
    Api made;
    made.web_view_get_type = stand_in_web_view_get_type;
    made.user_content_manager_new = [] {
      return static_cast<void*>(
          g_object_new(stand_in_manager_get_type(), nullptr));
    };
    made.register_script_message_handler = [](void*, const char*) -> gboolean {
      return TRUE;
    };
    made.web_view_get_settings = [](void*) {
      static void* settings =
          g_object_new(stand_in_settings_get_type(), nullptr);
      return settings;
    };
    made.web_view_load_html = [](void*, const char*, const char*) {};
    made.web_view_load_uri = [](void*, const char*) {};
    return made;
  }();
  return &api;
}

void ConfigureContext(const Api* api) {}

}  // namespace slimm_webkit

#endif  // RUNNER_TEST_WEBKIT_STAND_IN_H_
