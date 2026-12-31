// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'package:drift/native.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart';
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

  test('signing out leaves nothing', () async {
    await store.clear();
    expect(await ids(), isEmpty);
  });
}
