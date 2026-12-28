// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#include "key_order_guard.h"

#include <initializer_list>

namespace {

using KeyHandler = gboolean (*)(GtkWidget*, GdkEventKey*);

const char* kWatchedKey = "slimm-key-order-guard";
// IBus and Fcitx set one of these on a key they have seen: on one they put back into GTK's queue, and on every key when they look before the window does.
const guint kSeenByInputMethod = (1u << 24) | (1u << 25);
// Only a Dart that has stopped answering takes this long, and then keys must not pile up for good.
const guint kAnswerLimitMs = 5000;
// An input method in its own process answers within a few ms; one that takes a key without a sign costs this once.
const guint kInputMethodLimitMs = 150;
const guint kTextSettlesMs = 5;

struct Held {
  GtkWidget* view;
  GdkEvent* event;
};

struct Guard {
  void (*ask)(guint ticket) = nullptr;
  KeyHandler press = nullptr;
  KeyHandler release = nullptr;
  gboolean (*filter)(GtkIMContext*, GdkEventKey*) = nullptr;
  GQueue held = G_QUEUE_INIT;
  // The key Flutter is busy with; 0 when it is free.
  guint ticket = 0;
  guint last_ticket = 0;
  guint limit = 0;
  bool answered = false;
  bool input_method_busy = false;
  // The key the input method is busy with.
  guint16 busy_with = 0;
  // Set while a held key goes to an input method that takes it without a sign.
  bool taken_silently = false;
} g_guard;

void HandOver(GtkWidget* view, GdkEvent* event);

void SetLimit(guint ms, GSourceFunc reached) {
  if (g_guard.limit != 0) g_source_remove(g_guard.limit);
  g_guard.limit = ms == 0 ? 0 : g_timeout_add(ms, reached, nullptr);
}

void Next() {
  SetLimit(0, nullptr);
  g_guard.ticket = 0;
  while (g_guard.ticket == 0 && !g_queue_is_empty(&g_guard.held)) {
    auto* held = static_cast<Held*>(g_queue_pop_head(&g_guard.held));
    if (gtk_widget_get_mapped(held->view)) HandOver(held->view, held->event);
    g_object_unref(held->view);
    gdk_event_free(held->event);
    delete held;
  }
}

gboolean OnLimit(gpointer) {
  g_guard.limit = 0;
  g_guard.taken_silently = g_guard.answered && g_guard.input_method_busy;
  Next();
  return G_SOURCE_REMOVE;
}

// One key can bring several of these, so the next key waits for the rest of them.
void OnText() {
  g_guard.input_method_busy = false;
  g_guard.taken_silently = false;
  if (g_guard.ticket != 0 && g_guard.answered) SetLimit(kTextSettlesMs, OnLimit);
}

void HandOver(GtkWidget* view, GdkEvent* event) {
  if (++g_guard.last_ticket == 0) ++g_guard.last_ticket;
  g_guard.ticket = g_guard.last_ticket;
  g_guard.answered = false;
  g_guard.input_method_busy = false;
  SetLimit(kAnswerLimitMs, OnLimit);
  (event->type == GDK_KEY_PRESS ? g_guard.press : g_guard.release)(view, &event->key);
  g_guard.ask(g_guard.ticket);
}

gboolean OnKey(GtkWidget* view, GdkEventKey* key) {
  auto* event = reinterpret_cast<GdkEvent*>(key);
  // The rest of the key being worked on, so it goes ahead of those that wait.
  const bool returned = g_guard.input_method_busy && key->type == GDK_KEY_PRESS &&
                        key->hardware_keycode == g_guard.busy_with &&
                        (key->state & kSeenByInputMethod) != 0;
  if (g_guard.ticket == 0 || returned) {
    HandOver(view, event);
  } else {
    g_queue_push_tail(&g_guard.held, new Held{GTK_WIDGET(g_object_ref(view)),
                                              gdk_event_copy(event)});
  }
  return TRUE;
}

gboolean OnFilter(GtkIMContext* context, GdkEventKey* event) {
  if (g_object_get_data(G_OBJECT(context), kWatchedKey) == nullptr) {
    g_object_set_data(G_OBJECT(context), kWatchedKey, context);
    // After, so that the engine has sent the text on before the next key goes.
    for (const char* signal : {"commit", "preedit-changed", "preedit-end"}) {
      g_signal_connect_data(
          context, signal, G_CALLBACK(OnText), nullptr, nullptr,
          static_cast<GConnectFlags>(G_CONNECT_AFTER | G_CONNECT_SWAPPED));
    }
  }
  const guint ticket = g_guard.ticket;
  g_guard.input_method_busy = ticket != 0 && event->type == GDK_KEY_PRESS;
  if (event->type != GDK_KEY_PRESS || event->hardware_keycode != g_guard.busy_with) {
    g_guard.taken_silently = false;
  }
  g_guard.busy_with = event->hardware_keycode;
  const gboolean taken = g_guard.filter(context, event);
  if (!taken) g_guard.input_method_busy = false;
  return taken;
}

}  // namespace

void key_order_guard_install(GType view_type, void (*ask)(guint ticket)) {
  g_guard.ask = ask;
  auto* view = GTK_WIDGET_CLASS(g_type_class_ref(view_type));
  g_guard.press = view->key_press_event;
  g_guard.release = view->key_release_event;
  view->key_press_event = OnKey;
  view->key_release_event = OnKey;
  // The engine types through one of these, whichever input method is behind it.
  auto* input = GTK_IM_CONTEXT_CLASS(g_type_class_ref(GTK_TYPE_IM_MULTICONTEXT));
  g_guard.filter = input->filter_keypress;
  input->filter_keypress = OnFilter;
}

void key_order_guard_answered(guint ticket) {
  if (ticket != g_guard.ticket) return;
  g_guard.answered = true;
  // Its repeats would each wait in vain, and the key ran on for seconds after its release.
  if (g_guard.input_method_busy && !g_guard.taken_silently) {
    SetLimit(kInputMethodLimitMs, OnLimit);
  } else {
    Next();
  }
}
