#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif

#include "clipboard_image_channel.h"
#include "draw_destroy_guard.h"
#include "drop_data_guard.h"
#include "flutter/generated_plugin_registrant.h"
#include "flutter_view_focus.h"
#include "gl_context_guard.h"
#include "key_order_channel.h"
#include "linux_screen_overlay_channel.h"
#include "linux_second_instance_channel.h"
#include "linux_tray_probe_channel.h"
#include "linux_idle_channel.h"
#include "linux_window_mapped_channel.h"
#include "linux_window_present_channel.h"
#include "linux_window_suspended_channel.h"
#include "plug_extents_guard.h"
#include "view_present_guard.h"
#include "web_app_channel.h"
#include "youtube_player_channel.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  // Non-null once activation has run once; see my_application_activate.
  GtkWindow* window;
  FlBinaryMessenger* messenger;
  guint first_frame_watchdog;
};

// Seconds the window may stay hidden waiting for Flutter's first frame.
static const guint kFirstFrameTimeoutSeconds = 15;

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  if (self->first_frame_watchdog != 0) {
    g_source_remove(self->first_frame_watchdog);
    self->first_frame_watchdog = 0;
  }
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// A startup that never paints must not leave an invisible primary swallowing every relaunch.
static gboolean first_frame_watchdog_cb(gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  self->first_frame_watchdog = 0;
  g_warning("No first frame after %u s; showing the window anyway",
            kFirstFrameTimeoutSeconds);
  gtk_widget_show(GTK_WIDGET(self->window));
  return G_SOURCE_REMOVE;
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);

  if (self->window != nullptr) {
    // A second launch re-entered this process; bring the window back.
    linux_second_instance_channel_notify_focus();
    return;
  }

  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  self->window = window;

  // Use a header bar when running in GNOME as this is the common style used
  // by applications and is the setup most users will be using (e.g. Ubuntu
  // desktop).
  // If running on X and not using GNOME then just use a traditional title bar
  // in case the window manager does more exotic layout, e.g. tiling.
  // If running on Wayland assume the header bar will work (may need changing
  // if future cases occur).
  gboolean use_header_bar = TRUE;
#ifdef GDK_WINDOWING_X11
  GdkScreen* screen = gtk_window_get_screen(window);
  if (GDK_IS_X11_SCREEN(screen)) {
    const gchar* wm_name = gdk_x11_screen_get_window_manager_name(screen);
    if (g_strcmp0(wm_name, "GNOME Shell") != 0) {
      use_header_bar = FALSE;
    }
  }
#endif
  if (use_header_bar) {
    GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
    gtk_widget_show(GTK_WIDGET(header_bar));
    gtk_header_bar_set_title(header_bar, "slim-m");
    gtk_header_bar_set_show_close_button(header_bar, TRUE);
    gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  } else {
    gtk_window_set_title(window, "slim-m");
  }

  // 360x260 matches DesktopWindowShell.splashWindowSize (desktop_window_shell.dart): the GTK/Impeller embedder only completes a resize once a frame at the new size exists, so the window must be born at the splash size rather than resized into it after runApp.
  gtk_window_set_default_size(window, 360, 260);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  // The splash rounds its own corners, which needs an alpha channel; without a compositor the window stays opaque.
  GdkScreen* rgba_screen = gtk_widget_get_screen(GTK_WIDGET(window));
  GdkVisual* rgba_visual = gdk_screen_get_rgba_visual(rgba_screen);
  gboolean transparent =
      rgba_visual != nullptr && gdk_screen_is_composited(rgba_screen);
  if (transparent) {
    gtk_widget_set_visual(GTK_WIDGET(window), rgba_visual);
    gtk_widget_set_app_paintable(GTK_WIDGET(window), TRUE);
  }

  FlView* view = fl_view_new(project);
  plug_extents_guard_install(fl_view_get_type(), g_type_from_name("FlViewAccessible"));
  GdkRGBA background_color;
  gdk_rgba_parse(&background_color, transparent ? "#00000000" : "#000000");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  // An overlay around the view, which holds the YouTube player's webview out of sight; see youtube_player_channel.h.
  GtkWidget* overlay = gtk_overlay_new();
  gtk_widget_show(overlay);
  gtk_container_add(GTK_CONTAINER(overlay), GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), overlay);
  // A click in Flutter must take the keyboard back from the webview; see flutter_view_focus.h.
  flutter_view_focus_follow_presses(GTK_WIDGET(view));

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));
  self->first_frame_watchdog = g_timeout_add_seconds(
      kFirstFrameTimeoutSeconds, first_frame_watchdog_cb, self);

  drop_data_guard_install(GTK_WIDGET(view));
  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  self->messenger = fl_engine_get_binary_messenger(fl_view_get_engine(view));

  key_order_channel_register(self->messenger);

  // The desktop half of composer_clipboard_image_stub.dart's channel; see
  // clipboard_image_channel.h.
  clipboard_image_channel_register(self->messenger);

  // The desktop half of linux_tray_probe.dart's channel; see
  // linux_tray_probe_channel.h.
  linux_tray_probe_channel_register(self->messenger);

  // DesktopWindowShell's channel; see linux_second_instance_channel.h.
  linux_second_instance_channel_register(self->messenger);

  // The click-through overlay for viewers' marks on a shared screen; see linux_screen_overlay_channel.h.
  linux_screen_overlay_channel_register(self->messenger);

  // Lets the splash-to-real-window handoff wait for the splash to be mapped; see linux_window_mapped_channel.h.
  linux_window_mapped_channel_register(self->messenger, window);
  // A banner click raises the window under the server's activation token; see linux_window_present_channel.h.
  linux_window_present_channel_register(self->messenger, window);
  // A Wayland minimise changes no window state; see linux_window_suspended_channel.h.
  linux_window_suspended_channel_register(self->messenger, window);
  linux_idle_channel_register(self->messenger);
  youtube_player_channel_register(
      self->messenger,
      fl_engine_get_texture_registrar(fl_view_get_engine(view)),
      GTK_OVERLAY(overlay));
  web_app_channel_register(self->messenger, GTK_OVERLAY(overlay));

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    // Startup never ran on this path, so activating would build a window on an uninitialised GTK.
    g_warning("Failed to register application: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }

  g_application_activate(application);
  *exit_status = 0;

  // FALSE lets GApplication deliver the arguments to the primary instance's "command-line" signal, which the gtk plugin relays to app_links.
  return FALSE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application startup.

  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);

  draw_destroy_guard_install();
  gl_context_guard_install(fl_view_get_type());
  view_present_guard_install(fl_view_get_type());
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application shutdown.

  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  if (self->first_frame_watchdog != 0) {
    g_source_remove(self->first_frame_watchdog);
    self->first_frame_watchdog = 0;
  }
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line =
      my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

  // No NON_UNIQUE flag: a second launch re-enters activate() above, and HANDLES_COMMAND_LINE carries its slimm:// argument to the first.
  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     G_APPLICATION_HANDLES_COMMAND_LINE,
                                     nullptr));
}
