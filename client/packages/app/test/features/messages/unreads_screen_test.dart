// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Unreads: each unread channel with its new messages inline, done one by one
/// or all at once, without leaving the view.
library;

import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/providers/channel_notification_overrides_controller.dart';
import 'package:slimm_app/src/features/messages/providers/message_extras.dart';
import 'package:slimm_app/src/features/messages/providers/unread_run.dart';
import 'package:slimm_app/src/features/messages/screens/unreads_screen.dart';
import 'package:slimm_app/src/features/messages/widgets/unread_section.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/routing/modal_page.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/async_wait.dart';
import '../../support/fake_api.dart';

const _tokens = api.TokenPair(
  userId: 'self',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

api.Message _message(
  String id,
  String channelId,
  int seq,
  String content, {
  int? createdAt,
}) => api.Message(
  id: id,
  channelId: channelId,
  authorId: 'ada',
  authorDisplayName: 'Ada',
  seq: seq,
  content: content,
  createdAt: createdAt ?? seq * 1000,
  editedAt: null,
  mentionsMe: false,
);

class _Rig {
  final db = SlimmDatabase(NativeDatabase.memory());
  late final store = MessageStore(db);
  final posted = <List<String>>[];
  Map<String, Object?>? voicePage;
  int pageFetches = 0;
  bool failPages = false;
  late final ProviderContainer container;

  _Rig() {
    SharedPreferences.setMockInitialValues({});
    container = ProviderContainer(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
        storeProvider.overrideWith((ref) async => store),
        liveEventsProvider.overrideWithValue(const Stream.empty()),
        preferencesProvider.overrideWith(
          (ref) => SharedPreferences.getInstance(),
        ),
        mockApiOverride((request) async {
          if (request.url.path.endsWith('/messages')) pageFetches++;
          if (request.url.path.endsWith('/messages') && failPages) {
            return http.Response('{}', 500);
          }
          if (request.url.path == '/channels/dev/messages') {
            return http.Response(
              jsonEncode([?voicePage]),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          if (request.url.path != '/read-states/read') {
            return http.Response('{}', 404);
          }
          final ids = (jsonDecode(request.body)['channel_ids'] as List)
              .cast<String>();
          posted.add(ids);
          return http.Response(
            jsonEncode([
              for (final id in ids)
                {
                  'channel_id': id,
                  'last_read_seq': 99,
                  'unread': 0,
                  'manually_unread': false,
                },
            ]),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      ],
    );
  }

  Future<void> seed() async {
    await store.upsertChannels(const [
      api.Channel(id: 'gen', name: 'general', kind: 'text', createdAt: 1),
      api.Channel(id: 'dev', name: 'dev', kind: 'text', createdAt: 2),
    ]);
    await store.applyMessage(_message('m1', 'gen', 1, 'lunch at noon?'));
    await store.applyMessage(_message('m2', 'dev', 1, 'ship it'));
    await store.applyMessage(_message('m3', 'dev', 2, 'and then some'));
  }

  Future<void> open(WidgetTester tester) async {
    addTearDown(container.dispose);
    addTearDown(db.close);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: const UnreadsScreen(),
        ),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await pumpFrames(tester);
  }

  /// The screen pushed as its route, so a stray tap can reach the real barrier.
  Future<GoRouter> openRouted(WidgetTester tester, Size window) async {
    tester.view.physicalSize = window;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    addTearDown(container.dispose);
    addTearDown(db.close);
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => const Scaffold(body: Text('home')),
        ),
        GoRoute(
          path: '/unreads',
          pageBuilder: (context, state) =>
              modalPage(context, const UnreadsScreen()),
        ),
        GoRoute(
          path: '/channels/:id/m/:mid',
          builder: (context, state) => Scaffold(
            body: Text(
              'message ${state.pathParameters['id']} ${state.pathParameters['mid']}',
            ),
          ),
        ),
        GoRoute(
          path: '/channels/:id',
          builder: (context, state) =>
              Scaffold(body: Text('channel ${state.pathParameters['id']}')),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(
          theme: buildTheme(Brightness.light, AppTokens.light),
          routerConfig: router,
        ),
      ),
    );
    unawaited(router.push('/unreads'));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await pumpFrames(tester);
    return router;
  }
}

void main() {
  testWidgets('shows every unread channel with its new messages inline', (
    tester,
  ) async {
    final rig = _Rig();
    await tester.runAsync(rig.seed);
    await rig.open(tester);

    expect(find.text('lunch at noon?'), findsOneWidget);
    expect(find.text('ship it'), findsOneWidget);
    expect(find.text('and then some'), findsOneWidget);
  });

  testWidgets('marking one channel read leaves the others to read', (
    tester,
  ) async {
    final rig = _Rig();
    await tester.runAsync(rig.seed);
    await rig.open(tester);

    await tester.tap(find.byKey(unreadSectionDoneKey('dev')));
    await waitUntil(tester, () => rig.posted.isNotEmpty);
    await pumpFrames(tester);

    expect(rig.posted.single, ['dev']);
    expect(find.text('ship it'), findsNothing);
    expect(find.text('lunch at noon?'), findsOneWidget);
  });

  testWidgets('mark all read finishes with nothing unread', (tester) async {
    final rig = _Rig();
    await tester.runAsync(rig.seed);
    await rig.open(tester);

    await tester.tap(find.byKey(unreadsMarkAllKey));
    await waitUntil(tester, () => rig.posted.isNotEmpty);
    await pumpFrames(tester);

    expect(rig.posted.single, unorderedEquals(['gen', 'dev']));
    expect(find.text('You are all caught up.'), findsOneWidget);
  });

  testWidgets('shift+N marks the first channel done and steps to the next', (
    tester,
  ) async {
    final rig = _Rig();
    await tester.runAsync(rig.seed);
    await rig.open(tester);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await waitUntil(tester, () => rig.posted.isNotEmpty);
    await pumpFrames(tester);

    expect(rig.posted.single, hasLength(1));
    expect(
      find.byKey(unreadSectionDoneKey(rig.posted.single.single)),
      findsNothing,
    );
    expect(find.text('Mark read'), findsOneWidget);
  });

  testWidgets('a muted channel is left out', (tester) async {
    final rig = _Rig();
    await tester.runAsync(rig.seed);
    rig.container
        .read(channelNotificationOverridesProvider.notifier)
        .state = const ChannelNotificationOverridesState(
      byChannel: {'gen': api.NotificationPreference.nothing},
      settled: true,
    );
    await rig.open(tester);

    expect(find.text('lunch at noon?'), findsNothing);
    expect(find.text('ship it'), findsOneWidget);
  });

  testWidgets('a tap on a blank part of the phone screen keeps it open', (
    tester,
  ) async {
    final rig = _Rig();
    await tester.runAsync(rig.seed);
    await rig.openRouted(tester, const Size(360, 780));

    await tester.tapAt(const Offset(2, 770));
    await tester.tapAt(const Offset(358, 400));
    await tester.tapAt(const Offset(180, 770));
    await pumpFrames(tester);

    expect(find.text('Unreads'), findsOneWidget);
  });

  testWidgets('an attachment-only message says what it is', (tester) async {
    final rig = _Rig();
    await tester.runAsync(rig.seed);
    await tester.runAsync(
      () => rig.store.applyMessage(_message('m4', 'dev', 3, '')),
    );
    rig.voicePage = {
      'id': 'm4',
      'channel_id': 'dev',
      'author_id': 'ada',
      'seq': 3,
      'content': '',
      'created_at': 3000,
      'attachments': [
        {
          'id': 'a1',
          'filename': 'voice.ogg',
          'content_type': 'audio/ogg',
          'size': 10,
          'voice': true,
          'duration_ms': 2000,
        },
      ],
    };
    await rig.open(tester);
    await waitUntil(
      tester,
      () => find.text('Voice message').evaluate().isNotEmpty,
    );

    expect(find.text('Voice message'), findsOneWidget);
  });

  testWidgets('tapping a message opens its conversation at that message', (
    tester,
  ) async {
    final rig = _Rig();
    await tester.runAsync(rig.seed);
    await rig.openRouted(tester, const Size(360, 780));

    await tester.tap(find.text('and then some'));
    await pumpFrames(tester);

    expect(find.text('message dev m3'), findsOneWidget);
  });

  testWidgets('on a phone the name is a finger target and Mark read an icon', (
    tester,
  ) async {
    final rig = _Rig();
    await tester.runAsync(rig.seed);
    await rig.openRouted(tester, const Size(360, 780));

    final target = find.ancestor(
      of: find.text('#dev'),
      matching: find.byWidgetPredicate((w) => w is InkWell),
    );
    expect(tester.getSize(target).height, greaterThanOrEqualTo(44));
    expect(find.text('Mark read'), findsNothing);
    expect(find.byTooltip('Mark read'), findsNWidgets(2));
    expect(find.byIcon(AppIcons.hash), findsNothing);
  });

  testWidgets('a message from an earlier day carries its day', (tester) async {
    final rig = _Rig();
    final now = DateTime.now();
    final yesterday = DateTime(
      now.year,
      now.month,
      now.day - 1,
      12,
    ).millisecondsSinceEpoch;
    await tester.runAsync(() async {
      await rig.seed();
      await rig.store.applyMessage(
        _message('m9', 'dev', 3, 'old news', createdAt: yesterday),
      );
    });
    await rig.open(tester);

    expect(find.textContaining('Yesterday'), findsOneWidget);
  });

  testWidgets('a text channel header has no blank slot before its name', (
    tester,
  ) async {
    final rig = _Rig();
    await tester.runAsync(rig.seed);
    await rig.openRouted(tester, const Size(360, 780));

    final avatarLeft = tester.getTopLeft(find.text('Ada').first).dx - 32 - 12;
    expect(tester.getTopLeft(find.text('#dev')).dx, avatarLeft);
  });

  testWidgets('a run whose extras are already known fires no request', (
    tester,
  ) async {
    final rig = _Rig();
    await tester.runAsync(rig.seed);
    rig.container.read(messageExtrasProvider.notifier).applyMessages([
      _message('m1', 'gen', 1, 'lunch at noon?'),
      _message('m2', 'dev', 1, 'ship it'),
      _message('m3', 'dev', 2, 'and then some'),
    ]);
    await rig.open(tester);

    expect(find.text('and then some'), findsOneWidget);
    expect(rig.pageFetches, 0);
  });

  testWidgets('a failed fetch leaves the row drawn and logs it', (
    tester,
  ) async {
    final rig = _Rig();
    final logged = <String>[];
    api.AppLog.install(_Records(logged));
    addTearDown(() => api.AppLog.install(null));
    rig.failPages = true;
    await tester.runAsync(rig.seed);
    await rig.open(tester);

    expect(find.text('and then some'), findsOneWidget);
    expect(logged, contains('Could not load the attachments of an unread run'));
  });

  testWidgets('a run read again after it is let go is not fetched again', (
    tester,
  ) async {
    final rig = _Rig();
    await tester.runAsync(rig.seed);
    const key = (channelId: 'dev', lastReadSeq: 0);
    final run = rig.container.listen(unreadRunProvider(key), (_, _) {});
    addTearDown(run.close);
    await tester.runAsync(
      () => rig.container.read(unreadRunProvider(key).future),
    );

    for (var i = 0; i < 2; i++) {
      final held = rig.container.listen(unreadExtrasProvider(key), (_, _) {});
      await tester.runAsync(
        () => rig.container.read(unreadExtrasProvider(key).future),
      );
      held.close();
    }

    expect(rig.pageFetches, 1);
  });

  testWidgets('what a run fetched survives the retention sweep', (
    tester,
  ) async {
    final rig = _Rig();
    rig.voicePage = {
      'id': 'm3',
      'channel_id': 'dev',
      'author_id': 'ada',
      'seq': 2,
      'content': 'and then some',
      'created_at': 2000,
      'attachments': [
        {
          'id': 'a1',
          'filename': 'notes.pdf',
          'content_type': 'application/pdf',
          'size': 10,
        },
      ],
    };
    await tester.runAsync(rig.seed);
    await rig.open(tester);
    await waitUntil(
      tester,
      () => rig.container.read(messageExtrasProvider).containsKey('m3'),
    );

    rig.container
        .read(messageExtrasProvider.notifier)
        .retain(const {}, openChannelIds: const {});

    expect(rig.container.read(messageExtrasProvider), contains('m3'));
  });
}

class _Records implements api.LogSink {
  _Records(this.messages);

  final List<String> messages;

  @override
  void write(api.LogRecord record) => messages.add(record.message);
}
