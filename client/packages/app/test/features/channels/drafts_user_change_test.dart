// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Unsent words never reach whoever is signed in next, and theirs are never lost to them.
///
/// The ways the user of one tab changes: a sign-out and a sign-in here, a
/// sign-out or a sign-in taken up from another tab, and the stored session read
/// at launch. A rotation keeps the user. An account added or removed has a
/// container and a database of its own, so it is one of the same changes there.
/// The store can also change hands while the user of this tab stays: another tab
/// signs somebody else in, and a browser that keeps no sign-in never says so.
library;

import 'dart:async';

import 'package:drift/drift.dart'
    show ApplyInterceptor, QueryExecutor, QueryInterceptor;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/providers/channel_drafts.dart';
import 'package:slimm_app/src/features/channels/screens/channel_screen.dart';
import 'package:slimm_app/src/features/channels/screens/conversation_pane.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_text_controller.dart';
import 'package:slimm_app/src/features/messages/providers/pending_reply.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/sync/providers/sync_session_end.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/platform.dart' show CrossTab;
import 'package:slimm_platform/testing.dart';

import '../settings/home_shell_harness.dart' show quietClient, setup, teardown;

const _words = 'alice private words';

api.TokenPair _tokens(String userId) => api.TokenPair(
  userId: userId,
  accessToken: 'a-$userId',
  refreshToken: 'r-$userId',
  accessExpiresAt: 0,
);

/// The harness's sync never starts, so its part of a sign-out is called by hand.
final _clearAsSyncDoes = Provider(
  (ref) =>
      () => clearSessionState(ref, leaver: 'alice'),
);

final _field = find.byWidgetPredicate(
  (w) => w is TextField && w.controller is ComposerTextController,
);

class _Tab {
  _Tab(this.tester, this.container, this.db);

  final WidgetTester tester;
  final ProviderContainer container;
  final SlimmDatabase db;

  api.SessionStore get session => container.read(sessionProvider);
  ChannelDraftsController get drafts => container.read(channelDraftsProvider);
  String get shown => tester.widget<TextField>(_field).controller!.text;

  Future<Map<String, String>> onDisk() async =>
      (await tester.runAsync(() => MessageStore(db).drafts()))!;

  /// Shows [child]; [ConversationPane] leaves the tree while the store is unsettled, [ChannelScreen] stays.
  Future<void> show(Widget child) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: Scaffold(body: child),
        ),
      ),
    );
    await settle();
  }

  Future<void> settle() async {
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 2)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }
}

/// Answers the drafts late, as they were when they were read.
class _LateDrafts extends QueryInterceptor {
  Completer<void>? until;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final rows = await executor.runSelect(statement, args);
    if (statement.contains('channel_drafts')) await until?.future;
    return rows;
  }
}

/// A tab whose id takes a while to claim.
class _SlowTab implements CrossTab {
  final claimed = Completer<String?>();

  @override
  Future<String?> get tabId => claimed.future;

  @override
  Future<bool> anotherTabIsOpen() async => false;

  @override
  Future<T> exclusive<T>(String name, Future<T> Function() body) => body();

  @override
  Stream<void> get storageChanges => const Stream.empty();
}

/// A tab with c1 open and alice signed in to it, or nobody yet.
Future<_Tab> _aliceIn(
  WidgetTester tester,
  Widget screen, {
  bool signedIn = true,
}) async {
  tester.view.physicalSize = const Size(600, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final s = setup(httpClient: quietClient());
  final tab = _Tab(tester, s.container, s.db);
  if (signedIn) tab.session.set(_tokens('alice'));
  await tab.show(screen);
  expect(_field, findsOneWidget);
  return tab;
}

/// Another tab on the same database, where bob signed in and left [draft] in c1.
Future<void> _bobTypedElsewhere(_Tab tab, String draft) async {
  await tab.tester.runAsync(() async {
    final other = ProviderContainer(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        databaseProvider.overrideWith((ref) => tab.db),
      ],
    );
    other.read(sessionProvider).set(_tokens('bob'));
    final store = await other.read(storeProvider.future);
    await store.saveDraft('c1', draft, now: 1);
    other.dispose();
  });
}

void main() {
  final changes = <String, void Function(api.SessionStore session)>{
    "another tab's sign-in": (session) => session.adopt(_tokens('bob')),
    'a sign-out and a sign-in here': (session) => session
      ..clear()
      ..set(_tokens('bob')),
  };
  final screens = <String, Widget>{
    'the pane': const ConversationPane(channelId: 'c1'),
    'a screen that stays': const ChannelScreen(channelId: 'c1'),
  };

  for (final MapEntry(key: how, value: change) in changes.entries) {
    for (final MapEntry(key: where, value: screen) in screens.entries) {
      for (final saved in [true, false]) {
        testWidgets('words ${saved ? 'saved' : 'just typed'} in $where are '
            'not handed on by $how', (tester) async {
          final tab = await _aliceIn(tester, screen);
          await tester.enterText(_field, _words);
          if (saved) await tab.settle();
          expect(await tab.onDisk(), saved ? {'c1': _words} : isEmpty);

          change(tab.session);
          await tab.settle();

          expect(tab.shown, isEmpty);
          expect(tab.drafts.draftFor('c1'), isEmpty);
          expect(await tab.onDisk(), isEmpty);
          await tab.show(const SizedBox());
          await tab.show(screen);
          expect(tab.shown, isEmpty);
          expect(await tab.onDisk(), isEmpty);
          await teardown(tester, tab.container, tab.db);
        });
      }

      testWidgets("bob's own saved draft is there in $where after $how", (
        tester,
      ) async {
        final tab = await _aliceIn(tester, screen);
        await tester.enterText(_field, _words);
        await tab.settle();
        await _bobTypedElsewhere(tab, 'words of bob');

        change(tab.session);
        await tab.settle();

        expect(tab.shown, 'words of bob');
        expect(await tab.onDisk(), {'c1': 'words of bob'});
        await tab.show(const SizedBox());
        expect(await tab.onDisk(), {'c1': 'words of bob'});
        await teardown(tester, tab.container, tab.db);
      });
    }
  }

  testWidgets('a rotation of the same tokens leaves the open field alone', (
    tester,
  ) async {
    final tab = await _aliceIn(tester, screens['the pane']!);
    await tester.enterText(_field, _words);

    tab.session.adopt(_tokens('alice'));
    await tab.settle();

    expect(tab.shown, _words);
    expect(await tab.onDisk(), {'c1': _words});
    await teardown(tester, tab.container, tab.db);
  });

  for (final MapEntry(key: how, value: change) in changes.entries) {
    testWidgets('a reply being written is gone after $how', (tester) async {
      final tab = await _aliceIn(tester, screens['a screen that stays']!);
      tab.container.read(pendingReplyProvider.notifier).state = const Message(
        id: 'm1',
        channelId: 'c1',
        authorId: 'carol',
        authorDisplayName: 'Carol',
        seq: 1,
        content: 'said to alice',
        createdAt: 0,
        pending: false,
        failed: false,
      );
      await tab.settle();
      expect(find.textContaining('Replying to'), findsOneWidget);

      change(tab.session);
      await tab.settle();

      expect(find.textContaining('Replying to'), findsNothing);
      await teardown(tester, tab.container, tab.db);
    });
  }

  testWidgets('words typed before a start knew its user are kept and saved', (
    tester,
  ) async {
    final screen = screens['a screen that stays']!;
    final tab = await _aliceIn(tester, screen, signedIn: false);
    await tester.enterText(_field, _words);
    await tab.settle();

    tab.session.set(_tokens('alice'));
    await tab.settle();
    expect(tab.shown, _words);

    await tab.show(const SizedBox());
    expect(await tab.onDisk(), {'c1': _words});
    await teardown(tester, tab.container, tab.db);
  });

  for (final words in ['alice private words', '']) {
    testWidgets(
      'a tab still signed in as alice leaves the draft of bob, who '
      'took the store, when its field ${words.isEmpty ? 'empties' : 'saves'}',
      (tester) async {
        final screen = screens['a screen that stays']!;
        final tab = await _aliceIn(tester, screen);
        await tester.enterText(_field, 'typed before');
        await tab.settle();
        await _bobTypedElsewhere(tab, 'words of bob');

        await tester.enterText(_field, words);
        await tab.settle();
        expect(tab.shown, words, reason: 'she keeps her own field');
        expect(await tab.onDisk(), {'c1': 'words of bob'});

        tab.session.adopt(_tokens('bob'));
        await tab.settle();
        expect(tab.shown, 'words of bob');
        expect(await tab.onDisk(), {'c1': 'words of bob'});
        await teardown(tester, tab.container, tab.db);
      },
    );
  }

  group('before the drafts are read back', () {
    late _LateDrafts late;
    late _SlowTab slowTab;
    late SlimmDatabase db;
    late ProviderContainer container;

    setUp(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      late = _LateDrafts();
      slowTab = _SlowTab();
      db = SlimmDatabase(NativeDatabase.memory().interceptWith(late));
      addTearDown(db.close);
      container = ProviderContainer(
        overrides: [
          keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
          databaseProvider.overrideWith((ref) => db),
          crossTabProvider.overrideWithValue(slowTab),
        ],
      );
      addTearDown(container.dispose);
      container.read(sessionProvider).set(_tokens('alice'));
      final store = await container.read(storeProvider.future);
      await store.saveDraft('c1', _words, now: 1);
    });

    test(
      'the next person is not given what was read for the last one',
      () async {
        slowTab.claimed.complete(null);
        late.until = Completer();
        final drafts = container.read(channelDraftsProvider);
        await pumpEventQueue();

        container.read(sessionProvider).adopt(_tokens('bob'));
        await pumpEventQueue();
        late.until!.complete();
        await drafts.restored;
        await pumpEventQueue();

        expect(drafts.draftFor('c1'), isEmpty);
        expect(await MessageStore(db).drafts(), isEmpty);
      },
    );

    test('a store that became somebody else\'s gives nothing back', () async {
      final drafts = container.read(channelDraftsProvider);
      await pumpEventQueue();
      final store = MessageStore(db);
      await settleStoreOwner(store, 'bob');
      await store.saveDraft('c1', 'words of bob', now: 2);

      slowTab.claimed.complete(null);
      await drafts.restored;
      expect(drafts.draftFor('c1'), isEmpty);
    });

    test('a held send is not saved for the next person', () async {
      final drafts = container.read(channelDraftsProvider);
      drafts.hold('c1', 'a caption');
      await pumpEventQueue();

      container.read(sessionProvider).adopt(_tokens('bob'));
      await pumpEventQueue();
      slowTab.claimed.complete(null);
      await drafts.restored;
      await pumpEventQueue();

      expect(await MessageStore(db).drafts(), isEmpty);
    });

    test('an empty field that closes leaves the saved draft', () async {
      final drafts = container.read(channelDraftsProvider);
      drafts.save('c1', '');
      await pumpEventQueue();
      slowTab.claimed.complete(null);
      await drafts.restored;

      expect(await MessageStore(db).drafts(), {'c1': _words});
      expect(drafts.draftFor('c1'), _words);
    });
  });

  group('while the store is opening', () {
    late SlimmDatabase db;
    late Completer<SlimmDatabase> opening;
    late ProviderContainer container;

    setUp(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      db = SlimmDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      opening = Completer();
      container = ProviderContainer(
        overrides: [
          keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
          databaseProvider.overrideWith((ref) => opening.future),
        ],
      );
      addTearDown(container.dispose);
    });

    test('a draft typed then is not saved for whoever signs in', () async {
      container.read(sessionProvider).set(_tokens('alice'));
      final drafts = container.read(channelDraftsProvider);
      drafts.save('c1', _words);
      drafts.hold('c1', 'a caption');
      await pumpEventQueue();

      container.read(sessionProvider).adopt(_tokens('bob'));
      opening.complete(db);
      await drafts.restored;
      await pumpEventQueue();

      expect(await MessageStore(db).drafts(), isEmpty);
      expect(drafts.draftFor('c1'), isEmpty);
    });

    test('a save that lands after sign-out leaves no draft behind', () async {
      container.read(sessionProvider).set(_tokens('alice'));
      final drafts = container.read(channelDraftsProvider);
      drafts.save('c1', _words);
      await pumpEventQueue();

      container.read(sessionProvider).clear();
      opening.complete(db);
      await pumpEventQueue();

      expect(await MessageStore(db).drafts(), isEmpty);
    });

    test('rows read before a launch knows its user are not shown', () async {
      opening.complete(db);
      final last = ProviderContainer(
        overrides: [
          keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
          databaseProvider.overrideWith((ref) => db),
        ],
      );
      last.read(sessionProvider).set(_tokens('alice'));
      final store = await last.read(storeProvider.future);
      await store.saveDraft('c1', _words, now: 1);
      last.dispose();

      final drafts = container.read(channelDraftsProvider);
      await drafts.restored;
      await pumpEventQueue();
      expect(drafts.draftFor('c1'), isEmpty);

      container.read(sessionProvider).set(_tokens('bob'));
      await pumpEventQueue();
      await drafts.restored;
      expect(drafts.draftFor('c1'), isEmpty);
      expect(await store.drafts(), isEmpty);
    });
  });

  testWidgets('a draft outlives an end nobody asked for, and not a sign-out', (
    tester,
  ) async {
    for (final (end, kept) in [
      (api.SessionEnd.signedOut, true),
      (api.SessionEnd.byUser, false),
    ]) {
      final tab = await _aliceIn(tester, screens['the pane']!);
      await tester.enterText(_field, _words);
      await tab.settle();
      tab.session.clear(end: end);
      unawaited(tab.container.read(_clearAsSyncDoes)());
      await tab.settle();

      expect(await tab.onDisk(), kept ? {'c1': _words} : isEmpty);

      tab.session.set(_tokens('alice'));
      await tab.settle();
      expect(tab.drafts.draftFor('c1'), kept ? _words : isEmpty);
      await teardown(tester, tab.container, tab.db);
    }
  });
}
