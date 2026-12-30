// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Tests for the threads sheet's empty, loading and error states, the same
/// shape `pinned_messages_sheet_test.dart` already covers for its sibling,
/// plus that tapping a thread closes the sheet and opens it.
library;

import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/members/providers/blocks_controller.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_app/src/features/messages/providers/message_extras.dart';
import 'package:slimm_app/src/features/messages/providers/repost_checker.dart';
import 'package:slimm_app/src/features/messages/widgets/threads_sheet.dart';
import 'package:slimm_data/data.dart' show MessageStore, SlimmDatabase;
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';
import '../../support/async_wait.dart';
import '../../support/fake_api.dart';
import '../../support/fake_blocks.dart';

const _tokens = TokenPair(
  userId: 'self',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

/// A real (if minimal) [GoRouter], the same reason
/// `pinned_messages_sheet_test.dart`'s own `_pump` needs one: the sheet
/// captures the router before opening, and tapping a row navigates through it.
Future<void> _pump(
  WidgetTester tester,
  ProviderContainer container,
  String channelId,
) {
  final router = GoRouter(
    initialLocation: '/',
    routes: [
      GoRoute(
        path: '/',
        builder: (context, state) => Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showThreadsSheet(context, channelId),
              child: const Text('open'),
            ),
          ),
        ),
      ),
      GoRoute(
        path: Routes.channelPattern,
        builder: (context, state) =>
            Text('channel ${state.pathParameters['channelId']}'),
      ),
      GoRoute(
        path: Routes.threadPattern,
        builder: (context, state) =>
            Text('thread ${state.pathParameters['channelId']}'),
      ),
    ],
  );
  return tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        theme: buildTheme(Brightness.light, AppTokens.light),
        routerConfig: router,
      ),
    ),
  );
}

ProviderContainer _containerAnswering(
  Future<http.Response> Function(http.Request) handler, {
  Set<String> blocked = const {},
  MessageStore? store,
}) {
  final container = ProviderContainer(
    overrides: [
      blocksProvider.overrideWith(
        (ref) => FixedBlocksController(ref, BlocksState(ids: blocked)),
      ),
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(SessionStore(tokens: _tokens)),
      mockApiOverride(handler),
      if (store != null) storeProvider.overrideWith((ref) async => store),
    ],
  );
  return container;
}

void main() {
  testWidgets(
    'a failed first load says so and offers a retry that recovers it',
    (tester) async {
      var fail = true;
      final container = _containerAnswering((request) async {
        if (fail) return http.Response('server error', 500);
        return http.Response(
          '[]',
          200,
          headers: {'content-type': 'application/json'},
        );
      });
      addTearDown(container.dispose);

      await _pump(tester, container, 'c1');
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(find.text('Could not load threads.'), findsOneWidget);
      expect(
        find.byType(AppErrorState),
        findsOneWidget,
        reason: 'a failed fetch is the shared persistent error, not bare text',
      );
      expect(
        find.text('No threads yet'),
        findsNothing,
        reason: 'a failed load must never read as an honest empty state',
      );
      expect(find.byType(CircularProgressIndicator), findsNothing);

      fail = false;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();

      expect(find.text('No threads yet'), findsOneWidget);
      expect(
        find.byIcon(AppIcons.thread),
        findsOneWidget,
        reason: 'the same empty card the settings panes use',
      );
      expect(find.text('Could not load threads.'), findsNothing);
    },
  );

  testWidgets('an empty list reads as no threads yet, not an error', (
    tester,
  ) async {
    final container = _containerAnswering(
      (request) async => http.Response(
        '[]',
        200,
        headers: {'content-type': 'application/json'},
      ),
    );
    addTearDown(container.dispose);

    await _pump(tester, container, 'c1');
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('No threads yet'), findsOneWidget);
  });

  testWidgets('a 403 explains the denial and offers no retry', (tester) async {
    final container = _containerAnswering(
      (request) async => http.Response('forbidden', 403),
    );
    addTearDown(container.dispose);

    await _pump(tester, container, 'c1');
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(
      find.text('You do not have permission to see threads here.'),
      findsOneWidget,
    );
    expect(
      find.text('Retry'),
      findsNothing,
      reason: 'a 403 will not succeed on retry, so none is offered',
    );
  });

  testWidgets('tapping a thread closes the sheet and opens it', (tester) async {
    final container = _containerAnswering((request) async {
      // The row's batch profile lookup answers empty; it falls back to the cached name.
      final body = request.url.path == '/users'
          ? <Map<String, dynamic>>[]
          : [
              {
                'id': 't1',
                'parent_message_id': 'm1',
                'parent_content': 'the original message',
                'parent_author_id': 'other',
                'parent_author_display_name': 'Other',
                'created_at': 0,
                'reply_count': 2,
                'last_reply_at': 1,
                'unread_count': 1,
              },
            ];
      return http.Response(
        jsonEncode(body),
        200,
        headers: {'content-type': 'application/json'},
      );
    });
    addTearDown(container.dispose);

    await _pump(tester, container, 'c1');
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('the original message'), findsOneWidget);
    expect(find.text('2 replies'), findsOneWidget);

    await tester.tap(find.text('the original message'));
    await tester.pumpAndSettle();

    expect(
      find.text('No threads yet'),
      findsNothing,
      reason: 'the sheet must close on the way to the thread',
    );
    expect(find.text('thread t1'), findsOneWidget);
  });

  testWidgets('a private thread is listed in its own channel and opens', (
    tester,
  ) async {
    final db = SlimmDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = MessageStore(db);
    await store.upsertChannels(const [
      Channel(id: 'c1', name: 'help', kind: 'text', createdAt: 0),
      Channel(
        id: 'p1',
        name: 'ticket-0001',
        kind: 'text',
        createdAt: 1,
        privateUnder: 'c1',
      ),
      Channel(
        id: 'p2',
        name: 'another channel\'s',
        kind: 'text',
        createdAt: 1,
        privateUnder: 'c2',
      ),
    ]);
    final container = _containerAnswering(
      // An empty list of channels would take these out of the store again.
      (request) async => http.Response(
        '[]',
        request.url.path.endsWith('/threads') ? 200 : 404,
        headers: {'content-type': 'application/json'},
      ),
      store: store,
    );
    await container.read(storeProvider.future);

    await _pump(tester, container, 'c1');
    await tester.tap(find.text('open'));
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await pumpFrames(tester);
    }

    expect(find.text('No threads yet'), findsNothing);
    expect(find.text('another channel\'s'), findsNothing);
    await tester.tap(find.text('ticket-0001'));
    await pumpFrames(tester);
    expect(find.text('channel p1'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    container.dispose();
    await tester.pump(Duration.zero);
  });

  testWidgets('a thread on a blocked author\'s message is not listed', (
    tester,
  ) async {
    final container = _containerAnswering((request) async {
      final body = request.url.path == '/users'
          ? <Map<String, dynamic>>[]
          : [
              for (final (id, author) in [('t1', 'pest'), ('t2', 'friend')])
                {
                  'id': id,
                  'parent_message_id': 'm-$id',
                  'parent_content': 'message from $author',
                  'parent_author_id': author,
                  'parent_author_display_name': author,
                  'created_at': 0,
                  'reply_count': 2,
                  'last_reply_at': 1,
                  'unread_count': 0,
                },
            ];
      return http.Response(
        jsonEncode(body),
        200,
        headers: {'content-type': 'application/json'},
      );
    }, blocked: {'pest'});
    addTearDown(container.dispose);

    await _pump(tester, container, 'c1');
    await tester.tap(find.text('open'));
    await pumpFrames(tester);

    expect(find.text('message from friend'), findsOneWidget);
    expect(find.text('message from pest'), findsNothing);
    expect(find.text('pest'), findsNothing);

    // A bot's re-post of the blocked member, once the client holds that message.
    container
        .read(messageExtrasProvider.notifier)
        .applyMessage(
          const Message(
            id: 'm-t2',
            channelId: 'c1',
            authorId: 'friend',
            authorDisplayName: 'friend',
            seq: 1,
            content: 'message from friend',
            createdAt: 0,
            editedAt: null,
            repostOfAuthorId: 'pest',
          ),
        );
    await pumpFrames(tester);
    expect(find.text('message from friend'), findsNothing);
  });

  group('with more threads than the server lets one read in a go', () {
    const count = 60;
    const burst = 5;
    late List<String> asked;
    late int refused;
    late int left;

    /// Sixty threads on messages of [authorOf]; a bot's is a re-post when [reposts].
    ProviderContainer container({
      required String Function(int i) authorOf,
      bool reposts = true,
      Duration named = const Duration(seconds: 2),
    }) {
      asked = [];
      refused = 0;
      left = burst;
      http.Response json(Object body, [int status = 200]) => http.Response(
        jsonEncode(body),
        status,
        headers: {'content-type': 'application/json'},
      );
      final container = _containerAnswering((request) async {
        if (request.url.path == '/users') {
          return json([
            for (final id in request.url.queryParameters['ids']!.split(','))
              {
                'id': id,
                'username': id,
                'display_name': id,
                'created_at': 0,
                'is_bot': id == 'bot',
              },
          ]);
        }
        final i = int.tryParse(request.url.path.split('/m').last);
        if (i == null) {
          return json([
            for (var i = 0; i < count; i++)
              {
                'id': 't$i',
                'parent_message_id': 'm$i',
                'parent_content': 'words in $i',
                'parent_author_id': authorOf(i),
                'parent_author_display_name': authorOf(i),
                'created_at': 0,
                'reply_count': 1,
                'last_reply_at': 1,
                'unread_count': 0,
              },
          ]);
        }
        if (left == 0) {
          refused++;
          return json({
            'error': {'code': 'rate_limited', 'message': 'slow down'},
            'retry_after_seconds': named.inSeconds,
          }, 429);
        }
        left--;
        asked.add('m$i');
        return json({
          'id': 'm$i',
          'channel_id': 'c1',
          'author_id': 'bot',
          'seq': i + 1,
          'content': 'words in $i',
          'created_at': 0,
          if (reposts) 'repost_of_author_id': 'pest',
        });
      }, blocked: {'pest'});
      addTearDown(container.dispose);
      return container;
    }

    testWidgets('a refused check is asked again after the wait it was told', (
      tester,
    ) async {
      await _pump(tester, container(authorOf: (_) => 'bot'), 'c1');
      await tester.tap(find.text('open'));
      await pumpFrames(tester);
      expect(asked, hasLength(burst));
      expect(refused, inInclusiveRange(1, 3));
      expect(find.textContaining('words in'), findsWidgets);

      left = burst;
      final before = refused;
      await tester.pump(const Duration(milliseconds: 1500));
      expect(asked, hasLength(burst), reason: 'the server said two seconds');
      expect(refused, before);

      for (var i = 0; i < count && asked.length < count; i++) {
        left = burst;
        await tester.pump(const Duration(seconds: 2));
        await pumpFrames(tester);
      }
      expect(asked.toSet(), hasLength(count));
      expect(asked, hasLength(count), reason: 'each answered once');
      expect(find.textContaining('words in'), findsNothing);
    });

    testWidgets('only rows in view are asked about', (tester) async {
      final app = container(authorOf: (_) => 'bot', reposts: false);
      await _pump(tester, app, 'c1');
      await tester.tap(find.text('open'));
      left = count;
      await pumpFrames(tester);

      expect(asked, isNotEmpty);
      expect(asked.length, lessThan(count ~/ 2));
      expect(asked, isNot(contains('m${count - 1}')));
    });

    testWidgets('rows on screen are asked about before rows scrolled past', (
      tester,
    ) async {
      const named = Duration(seconds: 6); // Past what the client waits itself.
      final app = container(
        authorOf: (_) => 'bot',
        reposts: false,
        named: named,
      );
      await _pump(tester, app, 'c1');
      await tester.tap(find.text('open'));
      left = 0;
      await pumpFrames(tester);
      final last = find.text('words in ${count - 1}');
      for (var i = 0; i < count && last.evaluate().isEmpty; i++) {
        final row = tester.element(find.textContaining('words in').first);
        final position = Scrollable.of(row).position;
        position.jumpTo(position.maxScrollExtent);
        await tester.pump();
      }
      expect(last, findsOneWidget);
      expect(asked, isEmpty);

      left = repostCheckConcurrency;
      await tester.pump(named);
      await pumpFrames(tester);
      expect(asked, contains('m${count - 1}'));
      expect(asked, isNot(contains('m0')));
      left = count;
      await tester.pump(named);
      await pumpFrames(tester);
      expect(asked, contains('m0'), reason: 'passed rows still get their turn');
    });

    testWidgets('a message a person wrote is never asked about', (
      tester,
    ) async {
      final app = container(authorOf: (i) => i == 1 ? 'bot' : 'friend');
      await _pump(tester, app, 'c1');
      await tester.tap(find.text('open'));
      await pumpFrames(tester);

      expect(asked, ['m1']);
      expect(find.text('words in 0'), findsOneWidget);
      expect(find.text('words in 1'), findsNothing);
    });
  });

  testWidgets('a re-post of a blocked author this run never loaded is dropped '
      'too, also with only a reaction to it known', (tester) async {
    final asked = <String>[];
    final container = _containerAnswering((request) async {
      final path = request.url.path;
      final id = RegExp(
        r'^/channels/c1/messages/(\S+)$',
      ).firstMatch(path)?.group(1);
      if (id != null) asked.add(id);
      return http.Response(
        jsonEncode(switch (path) {
          '/users' => const <Object>[],
          _ when id != null => {
            'id': id,
            'channel_id': 'c1',
            'author_id': 'bot',
            'seq': 1,
            'content': 'words in $id',
            'created_at': 0,
            if (id != 'm3') 'repost_of_author_id': 'pest',
          },
          _ => [
            for (final id in ['m1', 'm2', 'm3'])
              {
                'id': 't-$id',
                'parent_message_id': id,
                'parent_content': 'words in $id',
                'parent_author_id': 'bot',
                'parent_author_display_name': 'bot',
                'created_at': 0,
                'reply_count': 2,
                'last_reply_at': 1,
                'unread_count': 0,
              },
          ],
        }),
        200,
        headers: {'content-type': 'application/json'},
      );
    });
    addTearDown(container.dispose);
    container
        .read(messageExtrasProvider.notifier)
        .applyLocalReactionToggle('m2', 'x', true);

    await _pump(tester, container, 'c1');
    await tester.tap(find.text('open'));
    await pumpFrames(tester);
    expect(asked, isEmpty, reason: 'nobody is blocked yet');
    expect(find.text('words in m1'), findsOneWidget);

    // The block list lands after the sheet opened.
    (container.read(blocksProvider.notifier) as FixedBlocksController).show(
      const BlocksState(ids: {'pest'}),
    );
    await pumpFrames(tester);

    expect(asked, unorderedEquals(['m1', 'm2', 'm3']));
    expect(find.text('words in m1'), findsNothing);
    expect(find.text('words in m2'), findsNothing);
    expect(find.text('words in m3'), findsOneWidget);
  });
}
