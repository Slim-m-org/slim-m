// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A direct message's last activity, which the rail sorts by.
library;

import 'package:drift/native.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart';
import 'package:flutter_test/flutter_test.dart';

api.Message _message(String id, String channelId, int seq, int createdAt) =>
    api.Message(
      id: id,
      channelId: channelId,
      authorId: 'u',
      authorDisplayName: 'U',
      seq: seq,
      content: 'hi',
      createdAt: createdAt,
      editedAt: null,
    );

void main() {
  late SlimmDatabase db;
  late MessageStore store;

  setUp(() async {
    db = SlimmDatabase(NativeDatabase.memory());
    store = MessageStore(db);
    await store.upsertChannels(const [
      api.Channel(id: 'a', name: 'A', kind: 'dm', createdAt: 5),
      api.Channel(id: 'b', name: 'B', kind: 'dm', createdAt: 6),
      api.Channel(id: 't', name: 'general', kind: 'text', createdAt: 1),
    ]);
  });
  tearDown(() => db.close());

  test('is the newest message held, else when it was opened', () async {
    await store.applyMessage(_message('m1', 'a', 1, 100));
    await store.applyMessage(_message('m2', 'a', 2, 200));
    await store.applyMessage(_message('m3', 't', 1, 900));
    expect(await store.watchDmActivity().first, {'a': 200, 'b': 6});
  });

  test('an older page arriving later does not move it back', () async {
    await store.applyMessage(_message('m2', 'a', 2, 200));
    await store.applyMessage(_message('m1', 'a', 1, 100));
    expect((await store.watchDmActivity().first)['a'], 200);
  });

  test('says whether anything is held from before a moment', () async {
    await store.applyMessage(_message('m1', 'a', 1, 100));
    expect(await store.hasMessageBefore('a', 101), isTrue);
    expect(await store.hasMessageBefore('a', 100), isFalse);
    expect(await store.hasMessageBefore('b', 1000), isFalse);
  });
}
