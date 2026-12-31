// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Unread thread rows under a busy or broken connection, a fold and a block, and where a tap lands.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/providers/collapsed_categories_preference.dart';
import 'package:slimm_app/src/features/channels/providers/threads.dart';
import 'package:slimm_app/src/features/channels/providers/unread_threads.dart';
import 'package:slimm_app/src/features/members/providers/blocks_controller.dart';
import 'package:slimm_app/src/features/messages/providers/message_jump.dart';
import 'package:slimm_app/src/features/messages/providers/repost_blocks.dart';
import 'package:slimm_app/src/sync/providers/sync_status.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/fake_blocks.dart';
import '../../support/rail_threads_rig.dart';

const _reply = api.ThreadUpdated(
  channelId: 'help',
  parentMessageId: 'm-a',
  threadChannelId: 'a',
  replyCount: 1,
);

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.text('help')), listen: false);

/// Remembers what it was asked for, since the seek itself needs a server.
class _Jumps extends MessageJumpController {
  _Jumps(super.ref);

  final asked = <(String, String)>[];

  @override
  Future<void> jumpTo(String channelId, String messageId) async =>
      asked.add((channelId, messageId));
}

void main() {
  testWidgets('a read that lands while the list is on its way clears the row', (
    tester,
  ) async {
    final events = StreamController<api.ServerEvent>.broadcast();
    addTearDown(events.close);
    final slow = Completer<List<Map<String, Object?>>>();
    var asks = 0;
    await pumpRailThreads(
      tester,
      threads: () => asks++ == 0 ? slow.future : [],
      events: events,
    );

    events.add(const api.ReadStateChanged(channelId: 'a', lastReadSeq: 1));
    await tester.pump();
    slow.complete([unreadThreadJson('a')]);
    await tester.pump();
    await tester.pump(unreadThreadsSettle);
    await tester.pump();
    await tester.pump();

    expect(asks, 2);
    expect(find.text('about a'), findsNothing);
  });

  testWidgets('a stream of replies is read once per rest', (tester) async {
    final events = StreamController<api.ServerEvent>.broadcast();
    addTearDown(events.close);
    var asks = 0;
    await pumpRailThreads(
      tester,
      threads: () {
        asks++;
        return [unreadThreadJson('a')];
      },
      events: events,
    );

    const gap = Duration(milliseconds: 100);
    for (var sent = Duration.zero; sent < unreadThreadsRest * 3; sent += gap) {
      events.add(_reply);
      await tester.pump(gap);
    }
    await tester.pump(unreadThreadsRest);
    await tester.pump();

    expect(asks, inInclusiveRange(3, 5));
  });

  testWidgets('a reconnect reads the list again', (tester) async {
    var listed = <Map<String, Object?>>[];
    await pumpRailThreads(tester, threads: () => listed);
    listed = [unreadThreadJson('a')];

    _container(tester).read(syncResyncProvider.notifier).state++;
    await tester.pump();
    await tester.pump();
    await tester.pump();

    expect(find.text('about a'), findsOneWidget);
  });

  testWidgets('a folded category still shows the thread, not its quiet rows', (
    tester,
  ) async {
    await pumpRailThreads(
      tester,
      threads: () => [unreadThreadJson('a')],
      channels: [
        railChannel('help', categoryId: 'cat'),
        railChannel('random', position: 1, categoryId: 'cat'),
      ],
      categories: const [
        ChannelCategoryRow(id: 'cat', name: 'Work', position: 0),
      ],
    );
    unawaited(
      _container(
        tester,
      ).read(collapsedCategoriesProvider.notifier).toggle('cat'),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('about a'), findsOneWidget);
    expect(find.text('help'), findsOneWidget);
    expect(find.text('random'), findsNothing);
  });

  testWidgets('a message a bot re-posted for a blocked person is not a title', (
    tester,
  ) async {
    await pumpRailThreads(
      tester,
      threads: () => [unreadThreadJson('a'), unreadThreadJson('b')],
      overrides: [
        blockedRepostIdsProvider.overrideWithValue(const MessageIdSet({'m-a'})),
      ],
    );

    expect(find.text('about a'), findsNothing);
    expect(find.text('about b'), findsOneWidget);
  });

  testWidgets(
    'an open thread on a blocked message is listed without its text',
    (tester) async {
      await pumpRailThreads(
        tester,
        threads: () => [],
        selectedId: 'help',
        overrides: [
          dockedThreadsProvider.overrideWith((ref) => {'help': 'a'}),
          threadParentProvider('a').overrideWith(
            (ref) async => const api.ThreadParent(
              parentChannelId: 'help',
              parentChannelName: 'help',
              parentMessageId: 'm-a',
              parentContent: 'about a',
              parentDeleted: false,
              parentAuthorId: 'u-blocked',
              parentAuthorDisplayName: 'Blocked',
            ),
          ),
          blocksProvider.overrideWith(
            (ref) => FixedBlocksController(
              ref,
              const BlocksState(ids: {'u-blocked'}, settled: true),
            ),
          ),
        ],
      );
      await tester.pump();

      expect(find.text('about a'), findsNothing);
      expect(find.text('Thread'), findsOneWidget);
    },
  );

  for (final (width, docked) in [(400.0, false), (1400.0, true)]) {
    testWidgets('a tap goes to the first new reply, docked: $docked', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      late _Jumps jumps;
      late GoRouter router;
      await pumpRailThreads(
        tester,
        threads: () => [unreadThreadJson('a')],
        overrides: [
          messageJumpProvider.overrideWith((ref) => jumps = _Jumps(ref)),
        ],
        app: (rail) {
          router = GoRouter(
            initialLocation: '/channels',
            routes: [
              GoRoute(
                path: '/channels',
                builder: (_, _) => Scaffold(body: rail),
                routes: [
                  GoRoute(
                    path: ':id',
                    builder: (_, _) => const Scaffold(body: Text('channel')),
                  ),
                ],
              ),
              GoRoute(
                path: '/thread/:id',
                builder: (_, state) => Scaffold(
                  body: Text('thread ${state.pathParameters['id']}'),
                ),
              ),
            ],
          );
          addTearDown(router.dispose);
          return MaterialApp.router(
            theme: buildTheme(Brightness.light, AppTokens.light),
            routerConfig: router,
          );
        },
      );
      final container = _container(tester);
      await tester.tap(find.text('about a'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      expect(jumps.asked, [('a', 'r-a')]);
      expect(
        container.read(dockedThreadsProvider),
        docked ? <String?, String>{'help': 'a'} : <String?, String>{},
      );
      expect(find.text('thread a'), docked ? findsNothing : findsOneWidget);
      expect(find.text('channel'), docked ? findsOneWidget : findsNothing);
    });
  }
}
