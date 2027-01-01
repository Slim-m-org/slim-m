// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A reply that is also meant for Discord keeps that choice on its row, so it
/// survives a restart, a failure and a retry; what a message says about Discord
/// is kept over live frames that leave it out.
library;

import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart';

api.Message _message({
  String id = 'm1',
  String content = 'hi',
  int? editedAt,
  bool onDiscord = false,
  api.DiscordReply? sentToDiscord,
}) =>
    api.Message(
      id: id,
      channelId: 'c1',
      authorId: 'ann',
      authorDisplayName: 'Ann',
      seq: 1,
      content: content,
      createdAt: 1000,
      editedAt: editedAt,
      onDiscord: onDiscord,
      sentToDiscord: sentToDiscord,
    );

const _channel = api.Channel(
  id: 'c1',
  name: 'general',
  kind: 'text',
  createdAt: 1,
  discordSync: api.DiscordLinkMode.replies,
);

Future<void> _queue(MessageStore store, {required bool toDiscord}) =>
    store.addPending(
      id: 'mine',
      channelId: 'c1',
      authorId: 'me',
      content: 'yes',
      replyToId: 'm1',
      toDiscord: toDiscord,
    );

void main() {
  late Directory dir;
  late File file;
  late SlimmDatabase db;
  late MessageStore store;

  Future<Message> only() async => (await store.channelSnapshot('c1')).single;

  Future<void> reopen() async {
    await db.close();
    db = SlimmDatabase(NativeDatabase(file));
    store = MessageStore(db);
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('slimm-discord-reply');
    file = File('${dir.path}/slimm.sqlite');
    db = SlimmDatabase(NativeDatabase(file));
    store = MessageStore(db);
    await store.upsertChannels([_channel]);
  });

  tearDown(() async {
    await db.close();
    await dir.delete(recursive: true);
  });

  test('a queued reply keeps its choice through a restart and a retry',
      () async {
    await _queue(store, toDiscord: true);
    expect((await only()).sentToDiscord, api.DiscordReply.waiting);

    await reopen();
    await failInterruptedSends(store);
    final failed = (await store.failedMessages()).single;
    expect(failed.sentToDiscord, api.DiscordReply.waiting);
  });

  test('a reply that stays here says nothing about Discord', () async {
    await _queue(store, toDiscord: false);
    expect((await only()).sentToDiscord, isNull);
  });

  test('a reply Discord cannot take stays here from then on', () async {
    await _queue(store, toDiscord: true);
    await store.markFailed('mine', reason: 'no', staysHere: true);
    final failed = await only();
    expect((failed.failed, failed.sentToDiscord), (true, null));
  });

  test('a message from Discord can be answered there after a restart',
      () async {
    await store.applyMessage(_message(onDiscord: true));
    await reopen();
    expect((await only()).onDiscord, isTrue);
    expect(
      (await store.channelRow('c1'))!.discordSync,
      api.DiscordLinkMode.replies,
    );
  });

  test('a live edit that leaves Discord out changes nothing about it',
      () async {
    await store.applyMessage(
      _message(onDiscord: true, sentToDiscord: api.DiscordReply.sent),
    );
    await store.applyEdited(_message(content: 'hello', editedAt: 2000));
    final held = await only();
    expect(held.content, 'hello');
    expect((held.onDiscord, held.sentToDiscord), (true, api.DiscordReply.sent));
  });

  test('a page is the last word, as when keeping up has ended', () async {
    await store.applyMessage(_message(onDiscord: true));
    await store.applyMessages([_message()]);
    expect((await only()).onDiscord, isFalse);
  });

  test('an answer that was overtaken does not undo that Discord has it',
      () async {
    await store.applyMessage(_message(sentToDiscord: api.DiscordReply.sent));
    await store.applyMessage(_message(sentToDiscord: api.DiscordReply.waiting));
    expect((await only()).sentToDiscord, api.DiscordReply.sent);
  });

  test('a refused reply can wait again', () async {
    await store.applyMessage(_message(sentToDiscord: api.DiscordReply.refused));
    await store.applyMessage(_message(sentToDiscord: api.DiscordReply.waiting));
    expect((await only()).sentToDiscord, api.DiscordReply.waiting);
  });

  test('an upgrading client keeps its messages and channels', () async {
    await store.applyMessage(_message());
    await db.customStatement('ALTER TABLE messages DROP COLUMN on_discord');
    await db
        .customStatement('ALTER TABLE messages DROP COLUMN sent_to_discord');
    await db.customStatement('ALTER TABLE channels DROP COLUMN discord_sync');
    await db.customStatement('PRAGMA user_version = 40');
    await reopen();
    final held = await only();
    expect((held.content, held.onDiscord), ('hi', false));
    expect((await store.channelRow('c1'))!.discordSync, isNull);
  });
}
