// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Dart's half of the Linux runner's `key_order_guard.h`, which holds a key back until the one before it is done.
library;

import 'package:flutter/services.dart' show BinaryMessenger;

/// Named to match `key_order_channel.cc`.
const keyOrderChannel = 'top.npcserver.slimm/key_order';

/// Answers the runner's empty message behind each key; its turn coming is the whole answer.
void answerKeyOrder(BinaryMessenger messenger) =>
    messenger.setMessageHandler(keyOrderChannel, (_) async => null);
