// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Linux runner holds every key until its message is answered, so an
/// unanswered one makes each key wait for the runner's limit.
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/desktop/key_order_channel.dart';

void main() {
  testWidgets('the message behind a key is answered', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    answerKeyOrder(messenger);
    addTearDown(() => messenger.setMessageHandler(keyOrderChannel, null));

    final answered = Completer<ByteData?>();
    unawaited(
      messenger.handlePlatformMessage(keyOrderChannel, null, answered.complete),
    );
    await tester.pump();

    expect(answered.isCompleted, isTrue);
  });
}
