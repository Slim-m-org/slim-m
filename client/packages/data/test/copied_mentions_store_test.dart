// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whom a copied text means is stored with that text, so that a name leads to
/// the right person after a restart and without a connection.
library;

import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart';

const _ann = [api.CopiedMention(userId: 'ann', start: 4, text: r'\@Ann')];
const _robin = [api.CopiedMention(userId: 'robin', start: 4, text: r'\@Ann')];

api.Message _message({
  String content = r'ask \@Ann',
  List<api.CopiedMention> mentions = _ann,
  api.ForwardedMessage? forwarded,
  int? editedAt,
}) =>
    api.Message(
      id: 'm1',
      channelId: 'c1',
      authorId: 'user-1',
      authorDisplayName: 'Bob',
      seq: 1,
      content: content,
      copiedMentions: mentions,
      createdAt: 1000,
      editedAt: editedAt,
      forwarded: forwarded,
    );

const _passedOn = api.ForwardedMessage(
  messageId: 'm0',
  channelId: 'c0',
  authorId: null,
  authorDisplayName: null,
  authorAvatarUpdatedAt: null,
  createdAt: 10,
  content: r'ask \@Ann',
  copiedMentions: _ann,
);

void main() {
  late SlimmDatabase db;
  late MessageStore store;

  Future<void> open(SlimmDatabase next) async {
    db = next;
    store = MessageStore(db);
    await store.upsertChannels([
      const api.Channel(id: 'c1', name: 'general', kind: 'text', createdAt: 1),
    ]);
  }

  setUp(() => open(SlimmDatabase(NativeDatabase.memory())));
  tearDown(() => db.close());

  Future<Message> held() async => (await store.channelSnapshot('c1')).single;

  test('it is there after a restart, for a forward as well', () async {
    final dir = await Directory.systemTemp.createTemp('slimm-copied-mentions');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/slimm.sqlite');
    await db.close();
    await open(SlimmDatabase(NativeDatabase(file)));
    await store.applyMessages([_message(forwarded: _passedOn)]);
    await db.close();

    await open(SlimmDatabase(NativeDatabase(file)));
    expect((await held()).copiedMentions, _ann);
    expect((await held()).forwarded!.copiedMentions, _ann);
  });

  test('the newest answer counts, and a new text has its own', () async {
    await store.applyMessages([_message()]);
    await store.applyMessages([_message(mentions: _robin)]);
    expect((await held()).copiedMentions, _robin);

    await store.applyEdited(
      _message(content: 'nobody', mentions: const [], editedAt: 2000),
    );
    expect((await held()).copiedMentions, isEmpty);

    await store.applyEdit('m1', r'ask \@Ann', 3000, mentions: _ann);
    expect((await held()).copiedMentions, _ann);
    await store.applyEdit('m1', 'nobody', 4000);
    expect((await held()).copiedMentions, isEmpty);
  });

  test('an edit seen before its message brings its own', () async {
    await store.applyEdit('m1', r'now \@Ann', 2000, mentions: _robin);
    await store.applyMessage(_message());
    expect((await held()).content, r'now \@Ann');
    expect((await held()).copiedMentions, _robin);
  });

  test('a forward whose original is gone means nobody', () async {
    await store.applyMessage(_message(forwarded: _passedOn));
    await store.removeForwardSnapshot('m1');
    expect((await held()).forwarded!.copiedMentions, isEmpty);
  });

  test('an upgrading client keeps its messages, which mean nobody yet',
      () async {
    final dir = await Directory.systemTemp.createTemp('slimm-migration-v40');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/slimm.sqlite');
    await db.close();
    await open(SlimmDatabase(NativeDatabase(file)));
    await store.applyMessage(_message());
    for (final column in ['copied_mentions', 'forwarded_mentions']) {
      await db.customStatement('ALTER TABLE messages DROP COLUMN $column');
    }
    await db.customStatement('PRAGMA user_version = 39');
    await db.close();

    await open(SlimmDatabase(NativeDatabase(file)));
    expect((await held()).content, r'ask \@Ann');
    expect((await held()).copiedMentions, isEmpty);
    await store.applyMessages([_message()]);
    expect((await held()).copiedMentions, _ann);
  });
}
