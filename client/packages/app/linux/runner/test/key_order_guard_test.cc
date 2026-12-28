// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

/// Run by scripts/lib/test_linux_runner_key_order.py under a private Xvfb.
/// View stands in for FlView: it asks "Dart" about each key and only types the
/// letter, through a real GtkIMMulticontext, when the answer is back. Dart is a
/// line of messages each way, handled in order. An input method in a process of
/// its own is one that takes the key and brings the text a moment later.
#include <gtk/gtk.h>

#include <cstdio>
#include <cstring>
#include <deque>
#include <functional>
#include <string>

#include "../key_order_guard.h"

namespace {

const int kTravelMs = 8;
// A key the input method takes without ever saying so.
const guint kSwallowed = GDK_KEY_F13;

struct Line {
  std::deque<std::function<void()>> waiting;

  void Send(std::function<void()> message) {
    waiting.push_back(std::move(message));
    g_timeout_add(kTravelMs, Arrive, this);
  }

  static gboolean Arrive(gpointer data) {
    auto* line = static_cast<Line*>(data);
    auto message = std::move(line->waiting.front());
    line->waiting.pop_front();
    message();
    return G_SOURCE_REMOVE;
  }
};

Line g_to_dart;
Line g_to_view;
std::string g_typed;
std::string g_field;
std::string g_sent;
int g_im_delay = -1;
bool g_im_returns_keys = false;
bool g_im_looks_first = false;
GtkWidget* g_view = nullptr;
GtkIMContext* g_context = nullptr;

using ViewClass = GtkEventBoxClass;
struct View {
  GtkEventBox parent;
};
G_DEFINE_TYPE(View, view, GTK_TYPE_EVENT_BOX)

gboolean BringText(gpointer data) {
  auto* event = static_cast<GdkEvent*>(data);
  if (g_im_returns_keys) {
    event->key.state |= 1u << 25;
    gtk_widget_event(g_view, event);
  } else {
    const char text[] = {static_cast<char>(event->key.keyval), 0};
    g_signal_emit_by_name(g_context, "commit", text);
  }
  gdk_event_free(event);
  return G_SOURCE_REMOVE;
}

gboolean (*g_simple_filter)(GtkIMContext*, GdkEventKey*) = nullptr;

gboolean Filter(GtkIMContext* context, GdkEventKey* event) {
  if (event->keyval == kSwallowed) return TRUE;
  const bool returned = (event->state & (1u << 25)) != 0;
  if (g_im_delay < 0 || returned) return g_simple_filter(context, event);
  if (event->type == GDK_KEY_PRESS) {
    g_timeout_add(g_im_delay, BringText, gdk_event_copy(reinterpret_cast<GdkEvent*>(event)));
  }
  return TRUE;
}

gboolean OnViewKey(GtkWidget* widget, GdkEventKey* key) {
  GdkEvent* event = gdk_event_copy(reinterpret_cast<GdkEvent*>(key));
  g_to_dart.Send([event] {
    const bool enter = event->key.keyval == GDK_KEY_Return;
    if (enter && event->type == GDK_KEY_PRESS) {
      g_sent += g_field + "\n";
      g_field.clear();
      g_to_view.Send([] { g_typed.clear(); });
    }
    g_to_view.Send([event, enter] {
      if (!enter) gtk_im_context_filter_keypress(g_context, &event->key);
      gdk_event_free(event);
    });
  });
  return TRUE;
}

void view_class_init(ViewClass* klass) {
  GTK_WIDGET_CLASS(klass)->key_press_event = OnViewKey;
  GTK_WIDGET_CLASS(klass)->key_release_event = OnViewKey;
}

void view_init(View*) {}

void OnCommit(GtkIMContext*, const char* text, gpointer) {
  g_typed += text;
  g_to_dart.Send([now = g_typed] { g_field = now; });
}

void Ask(guint ticket) {
  g_to_dart.Send([ticket] { g_to_view.Send([ticket] { key_order_guard_answered(ticket); }); });
}

void Key(GdkEventType type, guint keyval) {
  GdkEvent* event = gdk_event_new(type);
  event->key.window = GDK_WINDOW(g_object_ref(gtk_widget_get_window(g_view)));
  event->key.keyval = keyval;
  event->key.hardware_keycode = static_cast<guint16>(keyval);
  if (g_im_looks_first) event->key.state |= 1u << 25;
  event->key.time = GDK_CURRENT_TIME;
  gdk_event_set_device(event, gdk_seat_get_keyboard(gdk_display_get_default_seat(gdk_display_get_default())));
  gtk_widget_event(g_view, event);
  gdk_event_free(event);
}

void Run(int ms) {
  GMainLoop* loop = g_main_loop_new(nullptr, FALSE);
  g_timeout_add(ms, [](gpointer data) -> gboolean {
    g_main_loop_quit(static_cast<GMainLoop*>(data));
    return G_SOURCE_REMOVE;
  }, loop);
  g_main_loop_run(loop);
  g_main_loop_unref(loop);
}

/// Types [text] with a key every [gap] ms and says what left and what stayed.
bool Check(const char* what, const char* text, int gap, int limit_ms) {
  g_sent.clear();
  g_field.clear();
  g_typed.clear();
  for (const char* c = text; *c != 0; ++c) {
    const guint keyval = *c == '\n' ? static_cast<guint>(GDK_KEY_Return) : static_cast<guint>(*c);
    Key(GDK_KEY_PRESS, keyval);
    if (gap > 0) Run(gap);
    Key(GDK_KEY_RELEASE, keyval);
  }
  const gint64 begin = g_get_monotonic_time();
  while ((g_sent != text || !g_field.empty()) && g_get_monotonic_time() - begin < limit_ms * 1000) Run(5);
  Run(100);
  const bool good = g_sent == text && g_field.empty();
  if (!good) std::fprintf(stderr, "%s: sent '%s', left '%s'\n", what, g_sent.c_str(), g_field.c_str());
  return good;
}

}  // namespace

int main(int argc, char** argv) {
  const bool guarded = argc < 2 || std::strcmp(argv[1], "without-the-guard") != 0;
  gtk_init(&argc, &argv);
  // Below the guard, as the input method is behind GTK's own class.
  auto* input = GTK_IM_CONTEXT_CLASS(g_type_class_ref(GTK_TYPE_IM_MULTICONTEXT));
  g_simple_filter = input->filter_keypress;
  input->filter_keypress = Filter;
  if (guarded) key_order_guard_install(view_get_type(), Ask);

  GtkWidget* window = gtk_window_new(GTK_WINDOW_TOPLEVEL);
  g_view = GTK_WIDGET(g_object_new(view_get_type(), nullptr));
  gtk_container_add(GTK_CONTAINER(window), g_view);
  gtk_widget_show_all(window);
  g_context = gtk_im_multicontext_new();
  gtk_im_context_set_client_window(g_context, gtk_widget_get_window(g_view));
  g_signal_connect(g_context, "commit", G_CALLBACK(OnCommit), nullptr);

  const char* text = "apple robin\nand on\n";
  bool good = Check("fast typing", text, 4, 3000);
  if (!guarded) return good ? 0 : 1;
  good = Check("all at once", text, 0, 8000) && good;
  g_im_looks_first = true;
  good = Check("input method that sees every key first", text, 4, 8000) && good;
  g_im_looks_first = false;
  g_im_delay = 30;
  good = Check("input method that commits later", text, 4, 12000) && good;
  g_im_returns_keys = true;
  good = Check("input method that returns the key", text, 4, 20000) && good;
  g_im_delay = -1;
  for (int i = 0; i < 40; ++i) {
    Key(GDK_KEY_PRESS, kSwallowed);
    Run(25);
  }
  Key(GDK_KEY_RELEASE, kSwallowed);
  good = Check("after a held key the input method swallows", "ok\n", 4, 1000) && good;
  return good ? 0 : 1;
}
