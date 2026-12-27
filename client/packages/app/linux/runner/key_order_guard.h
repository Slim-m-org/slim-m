// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#ifndef RUNNER_KEY_ORDER_GUARD_H_
#define RUNNER_KEY_ORDER_GUARD_H_

#include <gtk/gtk.h>

/// Hands a [view_type] (FlView) one key at a time, the next only once Flutter has
/// answered the last and the input method has turned it into text.
///
/// FlView asks Dart about every key and types the letter after the answer, but it
/// does not wait before asking about the next key. Enter right after fast typing
/// then reached Dart ahead of the last letters: the message left cut short and the
/// letters stayed in the field. The Windows and macOS shells queue their keys.
///
/// [ask] must send a message to Dart behind the key and call
/// key_order_guard_answered with [ticket] when its reply is back: the key's own
/// answer travels ahead of it, and so does the text it became.
///
/// Drop this once the pinned Flutter's fl_keyboard_manager.cc or fl_view.cc holds
/// a key back until the one before it is done.
void key_order_guard_install(GType view_type, void (*ask)(guint ticket));

void key_order_guard_answered(guint ticket);

#endif  // RUNNER_KEY_ORDER_GUARD_H_
