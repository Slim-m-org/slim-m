// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#ifndef RUNNER_KEY_ORDER_CHANNEL_H_
#define RUNNER_KEY_ORDER_CHANNEL_H_

#include <flutter_linux/flutter_linux.h>

/// Installs key_order_guard.h for every FlView, with the empty message behind each
/// key that key_order_channel.dart answers.
void key_order_channel_register(FlBinaryMessenger* messenger);

#endif  // RUNNER_KEY_ORDER_CHANNEL_H_
