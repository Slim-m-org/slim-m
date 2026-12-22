// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A channel whose history was copied from elsewhere counts down from 2^40 in
/// steps and up from there, so its first message is not number one.
library;

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart';

const _base = 1 << 40;
const _step = 1024;

api.Message _message(int seq) => api.Message(
      id: 'm$seq',
      channelId: 'c1',
      authorId: 'user-1',
      authorDisplayName: 'User One',
      seq: seq,
      content: 'hello $seq',
      createdAt: 1000,
      editedAt: null,
    );

/// The [n]th newest copied message.
api.Message _copied(int n) => _message(_base - 1 - n * _step);

Future<MessageStore> _store() async {
  final db = SlimmDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  final store = MessageStore(db);
  await store.upsertChannels([
    const api.Channel(id: 'c1', name: 'moved', kind: 'text', createdAt: 1),
  ]);
  return store;
}

Future<Channel> _row(MessageStore store) async =>
    (await store.channelRow('c1'))!;

void main() {
  test('a start over lands on the copied head with nothing unread', () async {
    final store = await _store();
    await store.applyMessages(
      [for (var n = 0; n < 50; n++) _copied(n)],
      advance: CursorAdvance.always,
    );
    await store.coverCursor('c1', _base - 1);
    await store.setReadMarker('c1', _base - 1);

    final row = await _row(store);
    expect(row.cursor, _base - 1);
    expect(row.standingSeq > row.lastReadSeq, isFalse);
  });

  test('the first live message is one unread, not a trillion', () async {
    final store = await _store();
    await store.applyMessages([_copied(1), _copied(0)]);
    await store.setReadMarker('c1', _base - 1);
    await store.applyMessage(_message(_base));

    final row = await _row(store);
    expect(row.standingSeq - row.lastReadSeq, 1);
  });

  test('older pages keep the order and leave the cursor alone', () async {
    final store = await _store();
    await store.applyMessage(_message(_base));
    await store.applyMessages([for (var n = 9; n >= 0; n--) _copied(n)]);
    await store.applyMessages([for (var n = 19; n >= 10; n--) _copied(n)]);

    final held = await store.channelSnapshot('c1', limit: 100);
    final seqs = [for (final m in held) m.seq]..sort();
    expect(seqs.first, _base - 1 - 19 * _step);
    expect(seqs.last, _base);
    expect(seqs, hasLength(21));
    expect((await _row(store)).cursor, _base);
    expect(await store.oldestLocalSeq('c1'), seqs.first);
  });

  test('deleting the only live message stands back on the history', () async {
    final store = await _store();
    await store.applyMessages([_copied(1), _copied(0)]);
    await store.setReadMarker('c1', _base - 1);
    await store.applyMessage(_message(_base));

    await store.discard('m$_base');

    final row = await _row(store);
    expect(row.standingSeq, _base - 1);
    expect(row.standingSeq > row.lastReadSeq, isFalse);
  });
}
