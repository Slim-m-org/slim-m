// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Unreads fetches extras past the newest page, so a hidden or file-only row is right.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/messages/providers/message_extras.dart';

import '../../support/async_wait.dart';

import '../../support/unreads_rig.dart';

void main() {
  testWidgets('a file-only message behind a blocked page gets its label', (
    tester,
  ) async {
    final rig = UnreadsRig()..blockedIds.add('bob');
    final wire = <Map<String, Object?>>[
      unreadsWire('f1', 'ada', 3, ''),
      for (var seq = 4; seq <= 15; seq++)
        unreadsWire('b$seq', 'bob', seq, 'x$seq'),
    ];
    wire[0]['attachments'] = [
      {
        'id': 'a1',
        'filename': 'notes.pdf',
        'content_type': 'application/pdf',
        'size': 10,
      },
    ];
    rig.pageFor = (before) => unreadsPage(wire, before);
    await tester.runAsync(() async {
      await rig.seed();
      for (final m in wire) {
        await rig.store.applyMessage(api.Message.fromJson(m));
      }
    });
    await rig.open(tester);
    await waitUntil(
      tester,
      () => rig.container.read(messageExtrasProvider).containsKey('f1'),
    );

    expect(rig.container.read(messageExtrasProvider)['f1']?.attachments, [
      isA<api.Attachment>(),
    ]);
  });

  testWidgets('re-posts of a blocked member past the newest page drop out', (
    tester,
  ) async {
    final rig = UnreadsRig()..blockedIds.add('bob');
    final wire = [
      for (var seq = 3; seq <= 26; seq++)
        unreadsWire('r$seq', 'bot', seq, 'repost $seq')
          ..['repost_of_author_id'] = 'bob',
    ];
    rig.pageFor = (before) => unreadsPage(wire, before);
    await tester.runAsync(() async {
      await rig.seed();
      for (final m in wire) {
        await rig.store.applyMessage(api.Message.fromJson(m));
      }
    });
    await rig.open(tester);
    await waitUntil(tester, () => rig.pageFetches >= 3);
    await pumpFrames(tester);

    expect(find.textContaining('repost '), findsNothing);
  });

  testWidgets('a re-post only a live update touched is still looked up', (
    tester,
  ) async {
    final rig = UnreadsRig()..blockedIds.add('bob');
    final wire = [
      unreadsWire('r3', 'bot', 3, 'repost 3')..['repost_of_author_id'] = 'bob',
    ];
    rig.pageFor = (before) => unreadsPage(wire, before);
    await tester.runAsync(() async {
      await rig.seed();
      await rig.store.applyMessage(api.Message.fromJson(wire.single));
    });
    final extras = rig.container.read(messageExtrasProvider.notifier);
    for (final id in ['m2', 'm3', 'r3']) {
      extras.applyLocalReactionToggle(id, 'x', true);
    }
    await rig.open(tester);
    await waitUntil(tester, () => rig.pageFetches >= 1);
    await pumpFrames(tester);

    expect(find.textContaining('repost '), findsNothing);
  });
}
