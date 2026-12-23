// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A session can go without an event, as when a browser tab that keeps nothing
/// is closed, and leave its cache for whoever signs in next on the device.
library;

import 'dart:async';

import 'package:drift/drift.dart'
    show ApplyInterceptor, QueryExecutor, QueryInterceptor;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/sync/providers/sync_session_end.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_platform/testing.dart';

import '../support/fake_voice.dart';

api.TokenPair _tokens(String userId) => api.TokenPair(
  userId: userId,
  accessToken: 'a',
  refreshToken: 'r',
  accessExpiresAt: 0,
);

final _refProvider = Provider<Ref>((ref) => ref);

ProviderContainer _launch(FutureOr<SlimmDatabase> db) {
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      databaseProvider.overrideWith((ref) => db),
      voiceControllerProvider.overrideWith((ref) => FakeVoiceController(ref)),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

/// What alice left: her channels, a draft, and a message that never went out.
Future<SlimmDatabase> _leftByAlice([_HeldQueries? held]) async {
  final db = SlimmDatabase(
    NativeDatabase.memory().interceptWith(held ?? _HeldQueries()),
  );
  addTearDown(db.close);
  final launch = _launch(db);
  launch.read(sessionProvider).set(_tokens('alice'));
  final store = await launch.read(storeProvider.future);
  await store.upsertChannels([
    const api.Channel(id: 'c1', name: 'general', kind: 'text', createdAt: 0),
  ]);
  await store.saveDraft('c1', 'half a thought', now: 1);
  await store.addPending(
    id: 'm1',
    channelId: 'c1',
    authorId: 'alice',
    content: 'never went out',
  );
  await store.markFailed('m1', reason: 'offline');
  return db;
}

/// Keeps the store as it was for as long as [until] is open.
class _HeldQueries extends QueryInterceptor {
  Completer<void>? until;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    await until?.future;
    return executor.runSelect(statement, args);
  }
}

/// How alice's tab, left on the sign-in screen, comes to hold somebody else's store.
///
/// Every way the signed-in user of a tab changes: signing out and in here, a
/// sign-out or another person's sign-in taken up from another tab, and the
/// stored session read at launch. An account added or removed has a container
/// and a database of its own, so none of that changes a tab's user.
Future<(ProviderContainer, SlimmDatabase)> _bobWasHereMeanwhile({
  required bool bobSignsOut,
}) async {
  final db = SlimmDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  final tab = _launch(db);
  tab.read(sessionProvider).set(_tokens('alice'));
  await tab.read(storeProvider.future);
  tab.read(sessionProvider).adopt(null);
  await pumpEventQueue();

  final other = _launch(db);
  other.read(sessionProvider).set(_tokens('bob'));
  final bobs = await other.read(storeProvider.future);
  await bobs.saveDraft('b', 'draft of bob', now: 1);
  if (bobSignsOut) {
    other.read(sessionProvider).clear();
    await bobs.clear();
  }
  return (tab, db);
}

void main() {
  setUp(TestWidgetsFlutterBinding.ensureInitialized);

  for (final bobSignsOut in [false, true]) {
    test('signing in again after another tab was someone else\'s, who '
        '${bobSignsOut ? 'signed out' : 'closed it'}', () async {
      final (tab, db) = await _bobWasHereMeanwhile(bobSignsOut: bobSignsOut);

      tab.read(sessionProvider).set(_tokens('alice'));
      await pumpEventQueue();
      final store = await tab.read(storeProvider.future);
      expect(await store.drafts(), isEmpty, reason: "none of bob's words");

      await store.saveDraft('c1', 'draft of alice', now: 2);
      final reloaded = _launch(db);
      reloaded.read(sessionProvider).set(_tokens('alice'));
      final after = await reloaded.read(storeProvider.future);
      expect(await after.drafts(), {'c1': 'draft of alice'});
    });
  }

  test(
    'a sign-out while the store is being settled is not forgotten',
    () async {
      final held = _HeldQueries();
      final db = await _leftByAlice(held);
      final tab = _launch(db);
      tab.listen(storeProvider, (_, _) {});
      await tab.read(storeProvider.future);
      held.until = Completer();
      tab.read(sessionProvider).set(_tokens('alice'));
      await pumpEventQueue();
      tab.read(sessionProvider).adopt(null);
      await pumpEventQueue();
      held.until!.complete();
      await tab.read(storeProvider.future);

      final other = _launch(db);
      other.read(sessionProvider).set(_tokens('bob'));
      final bobs = await other.read(storeProvider.future);
      await bobs.saveDraft('b', 'draft of bob', now: 1);

      tab.read(sessionProvider).set(_tokens('alice'));
      await pumpEventQueue();
      final store = await tab.read(storeProvider.future);
      expect(await store.drafts(), isEmpty);
    },
  );

  test("another tab's sign-in taken up with no sign-out between", () async {
    final db = await _leftByAlice();
    final tab = _launch(db);
    tab.read(sessionProvider).set(_tokens('alice'));
    await tab.read(storeProvider.future);

    tab.read(sessionProvider).adopt(_tokens('bob'));
    await pumpEventQueue();
    final store = await tab.read(storeProvider.future);

    expect(await store.drafts(), isEmpty);
    expect(await store.failedMessages(), isEmpty);
  });

  test(
    "a rotation of the same person's tokens keeps the store in view",
    () async {
      final db = await _leftByAlice();
      final tab = _launch(db);
      tab.read(sessionProvider).set(_tokens('alice'));
      await tab.read(storeProvider.future);
      final seen = <AsyncValue<MessageStore>>[];
      tab.listen(storeProvider, (_, next) => seen.add(next));

      tab.read(sessionProvider).adopt(_tokens('alice'));
      await pumpEventQueue();

      expect(seen, isEmpty);
      expect(await tab.read(storeProvider).requireValue.drafts(), {
        'c1': 'half a thought',
      });
    },
  );

  test('the next person to sign in finds none of it', () async {
    final db = await _leftByAlice();
    final container = _launch(db);
    // Something already opened the store before anybody signed in.
    await container.read(storeProvider.future);

    container.read(sessionProvider).set(_tokens('bob'));
    await Future<void>.delayed(Duration.zero);
    final store = await container.read(storeProvider.future);

    expect(await store.allChannels(), isEmpty);
    expect(await store.drafts(), isEmpty);
    expect(await store.failedMessages(), isEmpty);
  });

  test('no reader is given the store before it is settled', () async {
    final held = _HeldQueries();
    final db = await _leftByAlice(held);
    final container = _launch(db);
    // The two ways the shell reads it: a rail's `when`, a palette's last value.
    final shown = Provider((ref) {
      final store = ref.watch(storeProvider);
      return (
        rail: store.whenOrNull(data: (store) => store),
        palette: store.valueOrNull,
      );
    });
    final given = <Object>[];
    container.listen(shown, (_, next) => given.add(next));
    await container.read(storeProvider.future);
    await Future<void>.delayed(Duration.zero);
    expect(container.read(shown).rail, isNotNull, reason: 'open, signed out');

    given.clear();
    held.until = Completer();
    container.read(sessionProvider).set(_tokens('bob'));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(container.read(shown), (rail: null, palette: null));
    expect(given, [(rail: null, palette: null)]);

    held.until!.complete();
    final store = await container.read(storeProvider.future);
    await Future<void>.delayed(Duration.zero);
    expect(container.read(shown), (rail: store, palette: store));
    expect(await store.allChannels(), isEmpty);
  });

  group('a clear that runs late after a sign-out', () {
    for (final (owner, kept) in [('bob', true), ('alice', false)]) {
      test(
        '${kept ? 'leaves' : 'empties'} a store that is $owner\'s',
        () async {
          final db = SlimmDatabase(NativeDatabase.memory());
          addTearDown(db.close);
          final store = MessageStore(db);
          await settleStoreOwner(store, owner);
          await store.saveDraft('c1', 'words of $owner', now: 1);
          final tab = _launch(db);

          await clearSessionState(tab.read(_refProvider), leaver: 'alice');

          expect(await store.drafts(), kept ? isNotEmpty : isEmpty);
        },
      );
    }
  });

  group('a store an older build left, which names no owner', () {
    late SlimmDatabase db;
    late Completer<SlimmDatabase> opening;
    late ProviderContainer tab;

    setUp(() async {
      db = SlimmDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final store = MessageStore(db);
      await store.upsertChannels([
        const api.Channel(id: 'dm', name: '', kind: 'dm', createdAt: 0),
      ]);
      await store.saveDraft('dm', 'half a thought', now: 1);
      opening = Completer();
      tab = _launch(opening.future);
      tab.read(sessionProvider).set(_tokens('alice'));
      // The first sync asks for the store at once.
      tab.listen(storeProvider, (_, _) {});
      await pumpEventQueue();
    });

    Future<void> expectNothingLeftFor(String userId) async {
      final store = await tab.read(storeProvider.future);
      expect(await store.allChannels(), isEmpty);
      expect(await store.drafts(), isEmpty);
      final owner = await db.select(db.storeOwners).getSingle();
      expect(owner.userId, userId);
    }

    test('is not handed to who signs in while it is opening', () async {
      tab.read(sessionProvider).clear();
      await pumpEventQueue();
      final ended = clearSessionState(tab.read(_refProvider));
      tab.read(sessionProvider).set(_tokens('bob'));
      await pumpEventQueue();

      opening.complete(db);
      await ended;
      await expectNothingLeftFor('bob');
    });

    test('nor to who takes over from another tab', () async {
      tab.read(sessionProvider).adopt(_tokens('bob'));
      await pumpEventQueue();

      opening.complete(db);
      await expectNothingLeftFor('bob');
    });

    test('nor to who signs in after it opened for nobody', () async {
      tab.read(sessionProvider).clear();
      await pumpEventQueue();
      opening.complete(db);
      await tab.read(storeProvider.future);

      tab.read(sessionProvider).set(_tokens('bob'));
      await pumpEventQueue();
      await expectNothingLeftFor('bob');
    });

    test('is kept for the person it was opened for', () async {
      opening.complete(db);
      final store = await tab.read(storeProvider.future);
      expect((await store.allChannels()).map((c) => c.id), ['dm']);
      expect(await store.drafts(), {'dm': 'half a thought'});
    });
  });

  test('the same person signing in again keeps it', () async {
    final db = await _leftByAlice();
    final container = _launch(db);
    await container.read(storeProvider.future);

    container.read(sessionProvider).set(_tokens('alice'));
    await Future<void>.delayed(Duration.zero);
    final store = await container.read(storeProvider.future);

    expect((await store.allChannels()).map((c) => c.id), ['c1']);
    expect(await store.drafts(), {'c1': 'half a thought'});
    expect((await store.failedMessages()).map((m) => m.id), ['m1']);
  });
}
