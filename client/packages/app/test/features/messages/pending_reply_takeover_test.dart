// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A reply asked for from a search hit lands in the composer of the channel it names, and only that one.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/channels/providers/channel_permissions.dart';
import 'package:slimm_app/src/features/messages/providers/pending_reply.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_data/data.dart';

import '../../channel_history_harness.dart';

Message _target(String channelId) => Message(
  id: 'm2',
  channelId: channelId,
  authorId: 'alice',
  authorDisplayName: 'alice',
  seq: 2,
  content: 'message 2',
  createdAt: 0,
  pending: false,
  failed: false,
);

Future<HistoryHarness> _mount(WidgetTester tester, String targetChannel) =>
    mountChannel(
      tester,
      serverSeqs: [1, 2],
      seededSeqs: [1, 2],
      syncStatus: SyncStatus.live,
      overrides: [
        myChannelPermissionsProvider.overrideWith(
          (ref, _) => Perm.sendMessages,
        ),
        pendingReplyProvider.overrideWith((ref) => _target(targetChannel)),
      ],
    );

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  testWidgets('the channel a pending reply names opens with it staged', (
    tester,
  ) async {
    final harness = await _mount(tester, 'c1');
    await flush(tester);

    expect(find.textContaining('Replying to'), findsOneWidget);
    expect(harness.container.read(pendingReplyProvider), isNull);
    await _unmount(tester);
  });

  testWidgets('a pending reply for another channel is left alone', (
    tester,
  ) async {
    final harness = await _mount(tester, 'elsewhere');
    await flush(tester);

    expect(find.textContaining('Replying to'), findsNothing);
    expect(harness.container.read(pendingReplyProvider)?.id, 'm2');
    await _unmount(tester);
  });
}
