// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the direct messages page shows of a conversation, kept across a
/// restart: the newest message, what it carries, and how many wait.
library;

import 'dart:io';

import 'package:drift/drift.dart' show Variable;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart';

api.Message _message(
  int seq, {
  String channelId = 'a',
  String content = 'hi',
  List<api.Attachment> attachments = const [],
  api.CallRecord? call,
  api.Poll? poll,
  String? repostOf,
  List<api.Embed> embeds = const [],
}) =>
    api.Message(
      id: '$channelId-$seq',
      channelId: channelId,
      authorId: 'u',
      authorDisplayName: 'U',
      seq: seq,
      content: content,
      createdAt: seq * 100,
      editedAt: null,
      attachments: attachments,
      call: call,
      poll: poll,
      repostOfAuthorId: repostOf,
      embeds: embeds,
    );

api.Attachment _file(
  String name,
  String type, {
  bool spoiler = false,
  api.VoiceInfo? voice,
}) =>
    api.Attachment(
      id: name,
      filename: name,
      contentType: type,
      size: 1,
      spoiler: spoiler,
      voice: voice,
    );

const _channels = [
  api.Channel(id: 'a', name: 'A', kind: 'dm', createdAt: 5),
  api.Channel(id: 'b', name: 'B', kind: 'dm', createdAt: 6),
  api.Channel(id: 't', name: 'general', kind: 'text', createdAt: 1),
];

void main() {
  group('a stored conversation', () {
    late SlimmDatabase db;
    late MessageStore store;

    setUp(() async {
      db = SlimmDatabase(NativeDatabase.memory());
      store = MessageStore(db);
      await store.upsertChannels(_channels);
    });
    tearDown(() => db.close());

    test('shows its newest message and how many wait', () async {
      await store.applyMessages([
        for (var i = 1; i <= 5; i++) _message(i, content: 'said $i'),
        _message(1, channelId: 't'),
      ]);
      await store.setReadMarker('a', 2);
      final previews = await store.watchDmPreviews().first;
      expect(previews.keys, unorderedEquals(['a', 'b']));
      expect(previews['a']!.message!.content, 'said 5');
      expect(previews['a']!.unread, 3);
      expect(previews['b']!.message, isNull);
      expect(previews['b']!.unread, 0);
    });

    test('falls back to the one before when the newest is deleted', () async {
      await store.applyMessages([
        _message(1, content: 'first'),
        _message(2, content: 'second'),
      ]);
      await store.discard('a-2');
      final previews = await store.watchDmPreviews().first;
      expect(previews['a']!.message!.content, 'first');
    });

    test('remembers a picture, and a live frame without it keeps it', () async {
      final photo = _message(
        1,
        content: '',
        attachments: [_file('hill.jpg', 'image/jpeg')],
      );
      await store.applyMessage(photo);
      await store.applyMessage(_message(1, content: ''));
      final previews = await store.watchDmPreviews().first;
      expect(previews['a']!.gist?.kind, GistKind.photo);
    });

    Future<MessageGist?> gist() async =>
        (await store.watchDmPreviews().first)['a']!.gist;

    test('counts what is still there, not what was deleted', () async {
      await store.applyMessages([for (var i = 1; i <= 5; i++) _message(i)]);
      await store.setReadMarker('a', 2);
      await store.discard('a-4');
      expect((await store.watchDmPreviews().first)['a']!.unread, 2);

      await store.setReadMarker('b', 0);
      await store.applyMessages([
        for (var i = 1; i <= 3; i++) _message(i, channelId: 'b'),
      ]);
      await store.discard('b-1');
      expect((await store.watchDmPreviews().first)['b']!.unread, 2);
    });

    test('still counts the messages it never fetched', () async {
      await store.applyMessages([
        for (var i = 1501; i <= 1550; i++) _message(i),
      ]);
      await store.setReadMarker('a', 200);
      expect((await store.watchDmPreviews().first)['a']!.unread, 1350);
    });

    test('follows an embed as a bot rewrites and clears it', () async {
      await store.applyMessage(
        _message(
          1,
          content: '',
          repostOf: 'x',
          embeds: const [api.Embed(title: 'Download 10%')],
        ),
      );
      await store.applyEmbeds('a-1', const [api.Embed(title: 'Done')]);
      expect(
        await gist(),
        const MessageGist(
          kind: GistKind.embed,
          text: 'Done',
          repostOfAuthorId: 'x',
        ),
      );
      await store.applyEmbeds('a-1', const []);
      expect(await gist(), const MessageGist(repostOfAuthorId: 'x'));
    });

    test('forgets the name of a removed file', () async {
      final files = [_file('a.pdf', 'text/a'), _file('b.pdf', 'text/b')];
      await store.applyMessage(_message(1, attachments: files));
      await store.applyAttachments('a-1', [files.last]);
      expect((await gist())?.text, 'b.pdf');
      await store.applyEmbeds('a-1', const [api.Embed(title: 'A link')]);
      expect((await gist())?.kind, GistKind.file);
      await store.applyAttachments('a-1', const []);
      final raw = await db.customSelect('SELECT gist FROM messages').get();
      expect(raw.single.data['gist'], isNull);
    });

    test("an edit of a bot's repost keeps the picture", () async {
      await store.applyMessage(
        _message(
          1,
          content: '',
          repostOf: 'x',
          attachments: [_file('hill.jpg', 'image/jpeg')],
        ),
      );
      await store.applyEdited(_message(1, content: '', repostOf: 'x'));
      expect((await gist())?.kind, GistKind.photo);
      expect((await gist())?.repostOfAuthorId, 'x');
    });

    test('a page from the server clears what changed while away', () async {
      await store.applyMessage(
        _message(1, embeds: const [api.Embed(title: 'Download 10%')]),
      );
      await store.applyMessages([_message(1)]);
      expect(await gist(), isNull);
    });

    test('finds each newest message through an index', () async {
      final rows = await db.customSelect(
        'EXPLAIN QUERY PLAN SELECT MAX(seq) FROM messages WHERE channel_id = ?',
        variables: [Variable.withString('a')],
      ).get();
      expect(rows.single.read<String>('detail'), contains('USING'));
    });
  });

  group('what a message carries', () {
    MessageGist? kept(api.Message message) =>
        MessageGist.decode(MessageGist.of(message)?.encode());

    test('is nothing for plain text and for text that cannot be read', () {
      expect(MessageGist.of(_message(1)), isNull);
      expect(MessageGist.decode('{'), isNull);
      expect(MessageGist.decode('[]'), isNull);
    });

    test('names each kind of file', () {
      GistKind? kind(List<api.Attachment> files) =>
          kept(_message(1, attachments: files))?.kind;
      expect(kind([_file('a.png', 'image/png')]), GistKind.photo);
      expect(kind([_file('a.mp4', 'video/mp4')]), GistKind.video);
      expect(kind([_file('a.pdf', 'application/pdf')]), GistKind.file);
      expect(
        kind([
          _file(
            'a.ogg',
            'audio/ogg',
            voice: const api.VoiceInfo(duration: Duration.zero, waveform: []),
          ),
        ]),
        GistKind.voice,
      );
      final two = kept(
        _message(
          1,
          attachments: [_file('a', 'image/png'), _file('b', 'image/png')],
        ),
      )!;
      expect((two.kind, two.count), (GistKind.files, 2));
    });

    test('leaves out the name of a hidden file', () {
      final hidden = MessageGist.of(
        _message(
          1,
          attachments: [_file('ending.pdf', 'application/pdf', spoiler: true)],
        ),
      )!;
      expect(hidden.encode(), isNot(contains('ending')));
    });

    test('keeps a call, a poll and whose words a bot carried', () {
      final call = kept(
        _message(
          1,
          call: const api.CallRecord(
            outcome: api.CallOutcome.timedOut,
            callerId: 'u',
          ),
        ),
      )!;
      expect(
        (call.kind, call.callOutcome, call.callerId),
        (GistKind.call, api.CallOutcome.timedOut, 'u'),
      );
      final poll = kept(
        _message(
          1,
          poll: const api.Poll(
            question: 'Which day?',
            options: [],
            totalVotes: 0,
            votedOption: null,
            closeAt: null,
            closed: false,
          ),
        ),
      )!;
      expect((poll.kind, poll.text), (GistKind.poll, 'Which day?'));
      expect(kept(_message(1, repostOf: 'x'))!.repostOfAuthorId, 'x');
    });
  });

  test(
      'an upgrade keeps the messages and steps each conversation, and no '
      'channel, one message back so the newest is sent again', () async {
    final dir = await Directory.systemTemp.createTemp('slimm-migration-v39');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/slimm.sqlite');
    final before = SlimmDatabase(NativeDatabase(file));
    final seeded = MessageStore(before);
    await seeded.upsertChannels(_channels);
    await seeded.applyMessages([
      for (final id in ['a', 't'])
        for (var i = 1; i <= 3; i++) _message(i, channelId: id),
    ]);
    await before.customStatement('ALTER TABLE messages DROP COLUMN gist');
    await before.customStatement('PRAGMA user_version = 38');
    await before.close();

    final db = SlimmDatabase(NativeDatabase(file));
    addTearDown(db.close);
    final store = MessageStore(db);
    Future<int> cursor(String id) async => (await store.channelRow(id))!.cursor;
    expect(await cursor('a'), 2);
    expect(await cursor('b'), 0);
    expect(await cursor('t'), 3);

    await store.applyMessage(
      _message(
        3,
        content: '',
        attachments: [_file('hill.jpg', 'image/jpeg')],
      ),
    );
    expect(await cursor('a'), 3);
    final preview = (await store.watchDmPreviews().first)['a']!;
    expect(preview.gist?.kind, GistKind.photo);
  });
}
