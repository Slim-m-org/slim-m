// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whose rows the local store holds: another person's go before anybody reads
/// them, and nobody loses their own to an update that starts recording it.
library;

import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart';
import 'package:slimm_data/src/connection/unsent_carry_over.dart';

Future<MessageStore> _store() async {
  final db = SlimmDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  return MessageStore(db);
}

Future<void> _fill(MessageStore store, {String? unsentBy}) async {
  await store.upsertChannels([
    const api.Channel(id: 'c1', name: 'general', kind: 'text', createdAt: 0),
  ]);
  await store.saveDraft('c1', 'half a thought', now: 1);
  if (unsentBy == null) return;
  await store.addPending(
    id: 'unsent-$unsentBy',
    channelId: 'c1',
    authorId: unsentBy,
    content: 'from $unsentBy',
    attachmentIds: ['file-$unsentBy'],
  );
  await store.markFailed('unsent-$unsentBy', reason: 'offline');
}

Future<Set<String>> _unsent(MessageStore store) async =>
    {for (final m in await store.failedMessages()) m.id};

void main() {
  test("another person's store is cleared, drafts and unsent messages included",
      () async {
    final store = await _store();
    expect(await settleStoreOwner(store, 'alice'), isNull);
    await _fill(store, unsentBy: 'alice');

    expect(await settleStoreOwner(store, 'bob'), ['c1']);

    expect(await store.allChannels(), isEmpty);
    expect(await store.drafts(), isEmpty);
    expect(await _unsent(store), isEmpty);
    expect(await store.db.select(store.db.pendingAttachments).get(), isEmpty);
    await _fill(store, unsentBy: 'bob');
    expect(await settleStoreOwner(store, 'bob'), isNull,
        reason: 'it is bob\'s from here on');
    expect(await _unsent(store), {'unsent-bob'});
  });

  test('the same person keeps everything on the next start', () async {
    final store = await _store();
    await settleStoreOwner(store, 'alice');
    await _fill(store, unsentBy: 'alice');
    expect(await settleStoreOwner(store, 'alice'), isNull);
    expect(await store.drafts(), {'c1': 'half a thought'});
    expect(await _unsent(store), {'unsent-alice'});
  });

  test('a sign-out clears the rows and still remembers whose store it was',
      () async {
    final store = await _store();
    await settleStoreOwner(store, 'alice');
    await store.clear();
    // A write that was in flight when the session ended lands after the clear.
    await _fill(store);
    expect(await settleStoreOwner(store, 'bob'), ['c1']);
    expect(await store.drafts(), isEmpty);
  });

  group('a store from before owners were recorded', () {
    test('is kept when the person has unsent messages in it', () async {
      final store = await _store();
      await _fill(store, unsentBy: 'alice');
      expect(await settleStoreOwner(store, 'alice'), isNull);
      expect(await store.drafts(), {'c1': 'half a thought'});
      expect(await _unsent(store), {'unsent-alice'});
    });

    test('is kept when it holds only drafts, which name nobody', () async {
      final store = await _store();
      await _fill(store);
      expect(await settleStoreOwner(store, 'alice'), isNull);
      expect(await store.drafts(), {'c1': 'half a thought'});
    });

    test('is cleared for the next person when another was signed in first',
        () async {
      final store = await _store();
      await _fill(store);
      expect(await settleStoreOwner(store, 'bob', firstUser: 'alice'), ['c1']);
      expect(await store.drafts(), isEmpty);
    });

    test('is kept for the person who was signed in first', () async {
      final store = await _store();
      await _fill(store);
      expect(
          await settleStoreOwner(store, 'alice', firstUser: 'alice'), isNull);
      expect(await store.drafts(), {'c1': 'half a thought'});
    });

    test("is cleared when only somebody else's unsent messages are in it",
        () async {
      final store = await _store();
      await _fill(store, unsentBy: 'alice');
      expect(await settleStoreOwner(store, 'bob'), ['c1']);
      expect(await store.drafts(), isEmpty);
      expect(await _unsent(store), isEmpty);
    });

    test('of two people keeps this one\'s and drops the other\'s unsent',
        () async {
      final store = await _store();
      await _fill(store, unsentBy: 'alice');
      await _fill(store, unsentBy: 'bob');
      expect(await settleStoreOwner(store, 'bob'), isNull);
      expect(await _unsent(store), {'unsent-bob'});
      expect(await store.drafts(), {'c1': 'half a thought'});
      final files = await store.db.select(store.db.pendingAttachments).get();
      expect(files.map((a) => a.messageId).toSet(), {'unsent-bob'});
    });
  });

  test('a damaged store carries its owner into the fresh one', () async {
    final old = await _store();
    await settleStoreOwner(old, 'alice');
    await _fill(old);
    final fresh = await _store();
    await (await UnsentCarryOver.read(old.db)).writeTo(fresh.db);
    expect(await settleStoreOwner(fresh, 'bob'), isNotNull);
    expect(await fresh.drafts(), isEmpty);
  });

  test('an older build in between makes the owner unknown again', () async {
    final dir = await Directory.systemTemp.createTemp('slimm-store-owner');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/slimm.sqlite');
    final before = SlimmDatabase(NativeDatabase(file));
    await settleStoreOwner(MessageStore(before), 'alice');
    // Bob signed in under the older build, which stamps its own version and records no owner.
    await _fill(MessageStore(before), unsentBy: 'bob');
    await before.customStatement('PRAGMA user_version = 36');
    await before.close();

    final db = SlimmDatabase(NativeDatabase(file));
    addTearDown(db.close);
    final store = MessageStore(db);
    expect(await settleStoreOwner(store, 'bob'), isNull);
    expect(await store.drafts(), {'c1': 'half a thought'});
    expect(await _unsent(store), {'unsent-bob'});
  });

  test(
      'an end nobody asked for keeps what only this device has, for them alone',
      () async {
    for (final next in ['alice', 'bob']) {
      final store = await _store();
      await settleStoreOwner(store, 'alice');
      await _fill(store, unsentBy: 'alice');

      expect(await clearStoreOf(store, 'alice', keepUnsent: true), ['c1']);
      expect(await store.allChannels(), isEmpty);
      await settleStoreOwner(store, next);

      final hers = next == 'alice';
      expect(await store.drafts(), hers ? {'c1': 'half a thought'} : isEmpty);
      expect(await _unsent(store), hers ? {'unsent-alice'} : isEmpty);
      final files = await store.db.select(store.db.pendingAttachments).get();
      expect(files, hasLength(hers ? 1 : 0));
    }
  });

  test('drafts kept in a store with no owner on record go to nobody else',
      () async {
    final store = await _store();
    await _fill(store);
    expect(await clearStoreOf(store, 'alice', keepUnsent: true), ['c1']);
    await settleStoreOwner(store, 'bob');
    expect(await store.drafts(), isEmpty);
  });

  test('a sign-out keeps nothing', () async {
    final store = await _store();
    await settleStoreOwner(store, 'alice');
    await _fill(store, unsentBy: 'alice');
    expect(await clearStoreOf(store, 'alice'), ['c1']);
    expect(await store.drafts(), isEmpty);
    expect(await _unsent(store), isEmpty);
  });
}
