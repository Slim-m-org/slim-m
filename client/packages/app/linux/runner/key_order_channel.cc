// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#include "key_order_channel.h"

#include "key_order_guard.h"

namespace {

const char* kChannelName = "top.npcserver.slimm/key_order";
FlBinaryMessenger* g_messenger = nullptr;

void OnReply(GObject* messenger, GAsyncResult* result, gpointer ticket) {
  g_autoptr(GError) error = nullptr;
  g_autoptr(GBytes) reply = fl_binary_messenger_send_on_channel_finish(
      FL_BINARY_MESSENGER(messenger), result, &error);
  key_order_guard_answered(GPOINTER_TO_UINT(ticket));
}

void Ask(guint ticket) {
  fl_binary_messenger_send_on_channel(g_messenger, kChannelName, nullptr, nullptr,
                                      OnReply, GUINT_TO_POINTER(ticket));
}

}  // namespace

void key_order_channel_register(FlBinaryMessenger* messenger) {
  g_messenger = messenger;
  key_order_guard_install(fl_view_get_type(), Ask);
}
