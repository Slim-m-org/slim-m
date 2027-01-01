// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A channel opened by a jump starts at its newest message and leaves it at
/// once, so what is below the message it goes to must not count as read.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/messages/providers/message_context_window.dart';
import 'package:slimm_app/src/features/messages/providers/message_jump.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';

import '../../channel_history_harness.dart';

class _Jump extends MessageJumpController {
  _Jump(super.ref) {
    state = const MessageJumpSeeking('c1', 'm3', 1);
  }

  void giveUp() => state = const MessageJumpFailed('c1', 'm3', 1);
}

void main() {
  testWidgets('nothing is read while the jump looks, the rest once it ends', (
    tester,
  ) async {
    late _Jump jump;
    var reads = 0;
    await mountChannel(
      tester,
      serverSeqs: [for (var seq = 1; seq <= 40; seq++) seq],
      seededSeqs: [for (var seq = 1; seq <= 40; seq++) seq],
      syncStatus: SyncStatus.live,
      answerFirst: (request) async {
        if (request.url.path.endsWith('/read')) reads++;
        return null;
      },
      overrides: [messageJumpProvider.overrideWith((ref) => jump = _Jump(ref))],
    );
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(reads, 0);

    jump.giveUp();
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(reads, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('a jump into a channel with nothing held yet lands in the live '
      'window, whose end reads it', (tester) async {
    final slow = Completer<void>();
    final harness = await mountChannel(
      tester,
      serverSeqs: [for (var seq = 1; seq <= 40; seq++) seq],
      seededSeqs: const [],
      syncStatus: SyncStatus.live,
      answerFirst: (request) async {
        if (request.url.path.endsWith('/messages')) await slow.future;
        return null;
      },
    );
    unawaited(
      harness.container.read(messageJumpProvider.notifier).jumpTo('c1', 'm20'),
    );
    await tester.pump(const Duration(milliseconds: 50));
    slow.complete();
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    expect(
      harness.container.read(messageJumpProvider),
      isA<MessageJumpArrived>(),
    );
    expect(harness.container.read(messageContextWindowProvider('c1')), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });
}
