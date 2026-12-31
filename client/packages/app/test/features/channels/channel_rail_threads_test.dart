// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Unread threads listed under their channel, and how that list stays current.
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/providers/unread_threads.dart';

import '../../support/rail_threads_rig.dart';

void main() {
  for (final canManage in [false, true]) {
    testWidgets(
      'an unread thread is a row under its channel, managing: $canManage',
      (tester) async {
        final semantics = tester.ensureSemantics();
        await pumpRailThreads(
          tester,
          threads: () => [unreadThreadJson('a', mentions: 2)],
          canManage: canManage,
        );

        final row = tester.getTopLeft(find.text('about a'));
        expect(row.dy, greaterThan(tester.getTopLeft(find.text('help')).dy));
        expect(row.dy, lessThan(tester.getTopLeft(find.text('random')).dy));
        expect(find.text('2'), findsOneWidget);
        expect(
          find.bySemanticsLabel(RegExp('Thread in help: about a, 2 mentions')),
          findsOneWidget,
        );
        semantics.dispose();
      },
    );
  }

  testWidgets('three are listed and the rest are counted', (tester) async {
    await pumpRailThreads(
      tester,
      threads: () => [for (var i = 0; i < 7; i++) unreadThreadJson('t$i')],
    );

    expect(find.text('about t2'), findsOneWidget);
    expect(find.text('about t3'), findsNothing);
    expect(find.text('4 more threads'), findsOneWidget);
  });

  testWidgets('a muted channel stays quiet, a mention included', (
    tester,
  ) async {
    await pumpRailThreads(
      tester,
      threads: () => [unreadThreadJson('a', mentions: 1)],
      helpOverride: api.NotificationPreference.nothing,
    );
    expect(find.text('about a'), findsNothing);
  });

  testWidgets('mentions only lists only the thread that mentions', (
    tester,
  ) async {
    await pumpRailThreads(
      tester,
      threads: () => [
        unreadThreadJson('plain'),
        unreadThreadJson('named', mentions: 1),
      ],
      helpOverride: api.NotificationPreference.mentions,
    );
    expect(find.text('about plain'), findsNothing);
    expect(find.text('about named'), findsOneWidget);
  });

  testWidgets('a long press offers to read and to mute', (tester) async {
    await pumpRailThreads(tester, threads: () => [unreadThreadJson('a')]);
    await tester.longPress(find.text('about a'));
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('Mark as read'), findsOneWidget);
    expect(find.text('Mute thread'), findsOneWidget);
  });

  testWidgets('a reply brings the row and a read on another device clears it', (
    tester,
  ) async {
    var listed = <Map<String, Object?>>[];
    final events = StreamController<api.ServerEvent>.broadcast();
    addTearDown(events.close);
    await pumpRailThreads(tester, threads: () => listed, events: events);
    expect(find.text('about a'), findsNothing);

    Future<void> deliver(api.ServerEvent event) async {
      events.add(event);
      await tester.pump(unreadThreadsRest);
      await tester.pump();
      await tester.pump();
      await tester.pump();
    }

    listed = [unreadThreadJson('a')];
    await deliver(
      const api.ThreadUpdated(
        channelId: 'help',
        parentMessageId: 'm-a',
        threadChannelId: 'a',
        replyCount: 1,
      ),
    );
    expect(find.text('about a'), findsOneWidget);

    listed = [];
    await deliver(const api.ReadStateChanged(channelId: 'a', lastReadSeq: 1));
    expect(find.text('about a'), findsNothing);
  });
}
