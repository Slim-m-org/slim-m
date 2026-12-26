// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show immutable, mapEquals;
import 'channel_standing.dart';
import 'database.dart';
import 'message_dto.dart';
import 'message_gist.dart';
import 'message_store.dart';

/// Reads the inbox needs on top of the transcript queries.
extension MessageStoreInbox on MessageStore {
  /// The delivered message at [seq] in [channelId], or null when this client
  /// does not hold it.
  Future<Message?> messageAtSeq(String channelId, int seq) async {
    final row = await (db.select(db.messages)
          ..where((m) => m.channelId.equals(channelId) & m.seq.equals(seq)))
        .getSingleOrNull();
    return row?.toDto();
  }

  /// When each direct message was last active, by the server's own rule for
  /// `GET /dms`: the newest message still held, else when it was opened.
  Stream<Map<String, int>> watchDmActivity() {
    return db
        .customSelect(
          'SELECT c.id AS id, COALESCE((SELECT m.created_at FROM messages m '
          'WHERE m.channel_id = c.id AND m.seq > 0 ORDER BY m.seq DESC LIMIT 1), '
          "c.created_at) AS active_at FROM channels c WHERE c.kind = 'dm'",
          readsFrom: {db.channels, db.messages},
        )
        .watch()
        .map(
          (rows) => {
            for (final row in rows)
              row.read<String>('id'): row.read<int>('active_at'),
          },
        )
        .distinct(mapEquals);
  }

  /// What a list of conversations says about each direct message, by channel
  /// id: one query for all of them, however many there are.
  Stream<Map<String, DmPreview>> watchDmPreviews() {
    return db
        .customSelect(
          'SELECT c.id AS dm_id, '
          'MAX(COALESCE(c.live_seq, c.cursor) - c.last_read_seq, 0) AS waiting, '
          'm.* FROM channels c LEFT JOIN messages m ON m.channel_id = c.id '
          'AND m.seq > 0 AND m.seq = '
          '(SELECT MAX(seq) FROM messages WHERE channel_id = c.id) '
          "WHERE c.kind = 'dm'",
          readsFrom: {db.channels, db.messages},
        )
        .watch()
        .map(
          (rows) => {
            for (final row in rows) row.read<String>('dm_id'): _preview(row),
          },
        )
        .distinct(mapEquals);
  }

  DmPreview _preview(QueryRow row) {
    final unread = row.read<int>('waiting');
    if (row.readNullable<String>('id') == null) {
      return DmPreview(unread: unread);
    }
    final message = db.messages.map(row.data);
    return DmPreview(
      unread: unread,
      message: message.toDto(),
      gist: MessageGist.decode(message.gist),
    );
  }

  /// Whether [channelId] holds a message sent before [createdAt].
  Future<bool> hasMessageBefore(String channelId, int createdAt) async {
    final query = db.select(db.messages)
      ..where(
        (m) =>
            m.channelId.equals(channelId) &
            m.createdAt.isSmallerThanValue(createdAt),
      )
      ..limit(1);
    return (await query.get()).isNotEmpty;
  }

  /// Every channel's standing seq (see [StandingChannel]), by id, read off the
  /// small channels table so a consumer never queries the transcript per
  /// channel. Emits only when one moves, not on every other write to a row.
  Stream<Map<String, int>> watchStandingSeqs() {
    final channels = db.channels;
    final standing = coalesce([channels.liveSeq, channels.cursor]);
    final query = db.selectOnly(channels)..addColumns([channels.id, standing]);
    return query
        .watch()
        .map(
          (rows) => {
            for (final row in rows) row.read(channels.id)!: row.read(standing)!,
          },
        )
        .distinct(mapEquals);
  }

  /// For each channel, the message the inbox shows: the one at its mention
  /// seq when given, else its newest delivered one. A channel this client holds
  /// nothing for is absent from the result.
  ///
  /// One query per [inboxChunk] channels, not one per channel, since the inbox
  /// re-reads this on every channel update.
  Future<Map<String, Message>> inboxMessages(
    Map<String, int?> mentionSeqByChannel,
  ) async {
    final found = <String, Message>{};
    final ids = mentionSeqByChannel.keys.toList(growable: false);
    for (var i = 0; i < ids.length; i += inboxChunk) {
      final chunk = ids.skip(i).take(inboxChunk).toList(growable: false);
      final variables = <Variable>[];
      final clauses = <String>[];
      for (final id in chunk) {
        final seq = mentionSeqByChannel[id];
        variables.add(Variable<String>(id));
        if (seq == null) {
          // Bound to the channel, not correlated to m, so it runs once and the seq is an index key.
          clauses.add(
            '(m.channel_id = ? AND m.seq = '
            '(SELECT MAX(seq) FROM messages WHERE channel_id = ?))',
          );
          variables.add(Variable<String>(id));
        } else {
          clauses.add('(m.channel_id = ? AND m.seq = ?)');
          variables.add(Variable<int>(seq));
        }
      }
      final rows = await db.customSelect(
        'SELECT m.* FROM messages m WHERE ${clauses.join(' OR ')}',
        variables: variables,
        readsFrom: {db.messages},
      ).get();
      for (final row in rows) {
        final message = db.messages.map(row.data).toDto();
        found[message.channelId] = message;
      }
    }
    return found;
  }
}

const inboxChunk = 300;

/// One conversation's newest message and how many wait to be read.
@immutable
class DmPreview {
  const DmPreview({required this.unread, this.message, this.gist});

  final int unread;

  /// Null while the conversation holds no message.
  final Message? message;

  /// What [message] carries beside its text.
  final MessageGist? gist;

  @override
  bool operator ==(Object other) =>
      other is DmPreview &&
      other.unread == unread &&
      other.message == message &&
      other.gist == gist;

  @override
  int get hashCode => Object.hash(unread, message, gist);
}
