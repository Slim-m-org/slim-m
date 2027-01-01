// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart';
import 'package:slimm_data/src/database.dart' show MessagesCompanion;
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _entry(String id, {String channel = 'c1', int at = 1}) => {
      'id': id,
      'channel_id': channel,
      'saved_at': at,
      'content': id,
    };

void main() {
  late SlimmDatabase db;
  late MessageStore store;

  setUp(() async {
    db = SlimmDatabase(NativeDatabase.memory());
    store = MessageStore(db);
    await store.upsertChannels(const [
      api.Channel(id: 'c1', name: 'one', kind: 'text', createdAt: 0),
      api.Channel(id: 'c2', name: 'two', kind: 'text', createdAt: 0),
    ]);
    await store.replaceSavedCopies([
      _entry('a', at: 1),
      _entry('b', channel: 'c2', at: 2),
    ]);
  });
  tearDown(() => db.close());

  Future<List<Object?>> ids() async =>
      [for (final entry in await store.savedCopies()) entry['id']];

  test('newest save first, and each answer replaces the list', () async {
    expect(await ids(), ['b', 'a']);
    await store.replaceSavedCopies([_entry('c')]);
    expect(await ids(), ['c']);
  });

  test('a channel taken away takes its saved copies', () async {
    await store.removeChannel('c1');
    expect(await ids(), ['b']);
  });

  test('a message the server reports deleted leaves the copy', () async {
    await store.discard('a');
    expect(await ids(), ['b']);
  });

  Future<String?> textOf(String id) async => (await store.savedCopies())
      .firstWhere((entry) => entry['id'] == id)['content'] as String?;

  test('a lost channel takes the copies of its threads nobody opened',
      () async {
    await store.replaceSavedCopies([_entry('t', channel: 'thread')]);
    await store.replaceChannels(const [
      api.Channel(id: 'c2', name: 'two', kind: 'text', createdAt: 0),
    ]);
    expect(await ids(), isEmpty);
  });

  test('an edit reaches the copy, held or not, and an older one does not',
      () async {
    await store.applyEdit('a', 'edited', 20);
    expect(await textOf('a'), 'edited');
    await store.applyEdit('a', 'late', 10);
    expect(await textOf('a'), 'edited');
  });

  test('an answer asked before a delete or an edit does not undo it', () async {
    await store.discard('a');
    await store.applyEdit('b', 'edited', 20);
    await store.replaceSavedCopies([_entry('a'), _entry('b')]);
    expect(await ids(), ['b']);
    expect(await textOf('b'), 'edited');
  });

  test('a removed original leaves nothing quoted in the copy', () async {
    await store.replaceSavedCopies([
      {
        ..._entry('f'),
        'forwarded': {
          'channel_id': 'c9',
          'message_id': 'm9',
          'content': 'secret',
          'author_display_name': 'Ada',
          'created_at': 1,
        },
      },
    ]);
    await store.removeForwardSnapshot('f');
    final forwarded = (await store.savedCopies()).single['forwarded'] as Map;
    expect(forwarded.values, isNot(contains('secret')));
    expect(forwarded.values, isNot(contains('Ada')));
    expect(forwarded['removed'], isTrue);
  });

  test('somebody else in the store neither reads nor writes the copy',
      () async {
    await settleStoreOwner(store, 'ada');
    await store.replaceSavedCopies([_entry('a')], owner: 'ada');
    await store.replaceSavedCopies([_entry('x')], owner: 'bob');
    expect(await store.savedCopies(owner: 'bob'), isEmpty);
    expect(await store.savedCopies(owner: 'ada'), hasLength(1));
  });

  test('messages written offline are retried in the order written', () async {
    for (final (id, at) in [('2', 20), ('1', 10), ('3', 30)]) {
      await db.into(db.messages).insert(
            MessagesCompanion.insert(
              id: id,
              channelId: 'c1',
              authorId: const Value('me'),
              seq: const Value(0),
              content: id,
              createdAt: at,
              failed: const Value(true),
            ),
          );
    }
    expect((await store.failedMessages()).map((m) => m.id), ['1', '2', '3']);
  });

  test('signing out leaves nothing', () async {
    await store.clear();
    expect(await ids(), isEmpty);
  });
}
