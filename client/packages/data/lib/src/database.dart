// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The local database: the client's single source of truth. Live pushes and
/// catch-up both write here first, so they converge; [applyMessage] keys rows
/// by the server's message id and only lets an equal or higher `seq` replace
/// one, so a duplicate or a late, older copy changes nothing.
library;

import 'package:drift/drift.dart';
import 'package:slimm_api/api.dart' show DiscordLinkMode, DiscordReply;

import 'copied_mentions.dart';
import 'message_dto.dart';
import 'channel_side_tables.dart';
import 'channels_table.dart';
import 'pending_attachments_table.dart';

export 'channel_side_tables.dart';
export 'channels_table.dart';

part 'database.g.dart';

/// Locally cached messages.
///
/// `@DataClassName('MessageRow')`: the same collision `ChannelCategories`
/// renames around above, this time with `message_dto.dart`'s own `Message` -
/// the plain DTO that is the only shape of a message anything outside this
/// package ever sees. See [MessageRowMapping] below for the one place a row
/// becomes one.
@DataClassName('MessageRow')
@TableIndex
    .sql('CREATE INDEX messages_channel_seq ON messages (channel_id, seq DESC)')
@TableIndex.sql('CREATE INDEX messages_author ON messages (author_id)')
@TableIndex
    .sql('CREATE INDEX messages_pending ON messages (id) WHERE pending = 1')
@TableIndex
    .sql('CREATE INDEX messages_failed ON messages (id) WHERE failed = 1')
class Messages extends Table {
  TextColumn get id => text()();
  TextColumn get channelId => text()();
  TextColumn get authorId => text().nullable()();

  /// Sent with the message so rendering a channel needs no lookup per sender.
  /// Null when the author was anonymized, exactly as [authorId] is.
  TextColumn get authorDisplayName => text().nullable()();

  /// Server order key. Zero while a message is only local (an optimistic echo
  /// that has not been acknowledged yet), so pending messages sort last.
  IntColumn get seq => integer().withDefault(const Constant(0))();
  TextColumn get content => text()();
  IntColumn get createdAt => integer()();
  IntColumn get editedAt => integer().nullable()();

  /// The message this one replies to, or null. Only ever the id: the
  /// parent's own content, author and liveness are read by looking that id
  /// up in this same table, never copied onto this row - there is nothing
  /// here for an edit or delete of the parent to leave stale.
  TextColumn get replyToId => text().nullable()();

  /// What this message forwards, snapshotted by the server when the forward
  /// was sent - all null together on a message that forwards nothing.
  ///
  /// Copied onto this row rather than resolved like [replyToId], because a
  /// forward's origin is in another channel this cache may not hold at all,
  /// and outlives being edited or deleted there. Nothing here goes stale:
  /// the snapshot is what was passed on, not what the original says now.
  TextColumn get forwardedMessageId => text().nullable()();
  TextColumn get forwardedChannelId => text().nullable()();
  TextColumn get forwardedAuthorId => text().nullable()();
  TextColumn get forwardedAuthorDisplayName => text().nullable()();
  IntColumn get forwardedAuthorAvatarUpdatedAt => integer().nullable()();
  IntColumn get forwardedCreatedAt => integer().nullable()();
  TextColumn get forwardedContent => text().nullable()();

  /// The forward's original was deleted or aged out; the snapshot is blank.
  BoolColumn get forwardedRemoved =>
      boolean().withDefault(const Constant(false))();

  /// The author or a moderator removed this message's link-preview cards.
  /// Stored so a cold start hides them without a REST read; nothing clears it.
  BoolColumn get linkPreviewsRemoved =>
      boolean().withDefault(const Constant(false))();

  /// Whether this message mentions the reader, as the server last said.
  /// Lets a deleted mention walk the channel's `mentionedSeq` back to the one before it.
  BoolColumn get mentionsMe => boolean().withDefault(const Constant(false))();

  /// A catch-up edit op hit a held mention and carried no flag, so only the server's mention marker can say whether it survived.
  BoolColumn get mentionUnsure =>
      boolean().withDefault(const Constant(false))();

  /// True while the send is in flight. The UI shows these differently and they
  /// are replaced in place by the server's copy on acknowledgement.
  BoolColumn get pending => boolean().withDefault(const Constant(false))();

  /// True when the send failed and the user can retry it.
  BoolColumn get failed => boolean().withDefault(const Constant(false))();

  /// Why [failed] is true, in the server's own words (its `error` body, or a
  /// transport failure's own message) - never a generic "send failed" with
  /// nothing behind it. Null whenever [failed] is false.
  TextColumn get failureReason => text().nullable()();

  /// What the message carries beside its text, as [MessageGist] writes it, so a
  /// list can name a photo without a request. Null when it carries nothing, and
  /// on a row stored before this was kept.
  TextColumn get gist => text().nullable()();

  /// Whom [content] and [forwardedContent] mean, as `encodeMentions` writes it
  /// and always written with the text it belongs to.
  TextColumn get copiedMentions => text().nullable()();
  TextColumn get forwardedMentions => text().nullable()();

  /// It came from Discord, and a reply can go there.
  BoolColumn get onDiscord => boolean().withDefault(const Constant(false))();

  /// How this reply stands on Discord. On an unsent row it is the writer's
  /// choice, which a retry carries again.
  TextColumn get sentToDiscord => textEnum<DiscordReply>().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

/// A union, not `pending = 1 OR failed = 1`, because sqlite serves each
/// partial index only for its own term and scans the table for the OR.
const pendingOrFailedIdsSql = 'SELECT id FROM messages WHERE pending = 1 '
    'UNION SELECT id FROM messages WHERE failed = 1';

/// Maps a locally stored row to the DTO everything outside this package
/// reads instead, so nothing beyond here needs drift at all.
extension MessageRowMapping on MessageRow {
  Message toDto() => Message(
        id: id,
        channelId: channelId,
        authorId: authorId,
        authorDisplayName: authorDisplayName,
        seq: seq,
        content: content,
        copiedMentions: decodeMentions(copiedMentions),
        createdAt: createdAt,
        editedAt: editedAt,
        replyToId: replyToId,
        forwarded: forwardedMessageId == null
            ? null
            : ForwardedMessage(
                messageId: forwardedMessageId!,
                channelId: forwardedChannelId!,
                authorId: forwardedAuthorId,
                authorDisplayName: forwardedAuthorDisplayName,
                authorAvatarUpdatedAt: forwardedAuthorAvatarUpdatedAt,
                createdAt: forwardedCreatedAt!,
                content: forwardedContent!,
                copiedMentions: decodeMentions(forwardedMentions),
                removed: forwardedRemoved,
              ),
        linkPreviewsRemoved: linkPreviewsRemoved,
        onDiscord: onDiscord,
        sentToDiscord: sentToDiscord,
        pending: pending,
        failed: failed,
        failureReason: failureReason,
      );
}

/// The schema this build reads and writes; two browser tabs share one open
/// database only when they agree on it.
const slimmSchemaVersion = 42;

@DriftDatabase(
  tables: [
    Channels,
    Messages,
    ChannelCategories,
    ChannelDrafts,
    PendingAttachments,
    CanvasPersonalLayouts,
    StoreOwners,
    SavedCopies
  ],
)
class SlimmDatabase extends _$SlimmDatabase {
  SlimmDatabase(super.e);

  @override
  int get schemaVersion => slimmSchemaVersion;

  /// drift 2.35.2 walks its live watches while ended ones are still being
  /// dropped, and throws before the database file is closed. Nothing new is
  /// queued once closing has begun, so asking again gets there.
  @override
  Future<void> close() async {
    while (true) {
      try {
        return await super.close();
      } on ConcurrentModificationError {
        continue;
      }
    }
  }

  /// An older build that opens this cache stamps its own lower version on it
  /// and keeps the newer columns, so the next upgrade meets columns it already has.
  Future<void> _addColumnOnce(
    Migrator m,
    TableInfo<Table, Object?> table,
    GeneratedColumn column,
  ) =>
      _addMissingColumns(m, table, [column]);

  Future<void> _addMissingColumns(
    Migrator m,
    TableInfo<Table, Object?> table,
    List<GeneratedColumn> columns,
  ) async {
    final existing = await customSelect(
      'SELECT name FROM pragma_table_info(?)',
      variables: [Variable.withString(table.actualTableName)],
    ).get();
    final names = {for (final row in existing) row.read<String>('name')};
    for (final column in columns) {
      if (!names.contains(column.name)) await m.addColumn(table, column);
    }
  }

  /// Caches from before v26 already hold messages_channel_seq, made by hand at open.
  Future<void> _createIndexOnce(Index index) => customStatement(
        index.createStatementsByDialect.values.first
            .replaceFirst('CREATE INDEX ', 'CREATE INDEX IF NOT EXISTS '),
      );

  /// Finishes what an earlier creation began, by this build or an older one: a
  /// browser stores the tables before the version that says they are complete.
  Future<void> _create(Migrator m) async {
    for (final entity in allSchemaEntities) {
      if (entity is Index) {
        await _createIndexOnce(entity);
        continue;
      }
      await m.create(entity);
      if (entity is TableInfo<Table, Object?>) {
        await _addMissingColumns(m, entity, entity.$columns);
      }
    }
  }

  /// Each step runs when the upgrade starts below its version (and at or
  /// above [_UpgradeStep.minFrom]); order matters, a step may rely on earlier ones.
  List<_UpgradeStep> _upgradeSteps(Migrator m) => [
        _UpgradeStep(
            2, () => _addColumnOnce(m, messages, messages.authorDisplayName)),
        // Channels are refetched whole on every sync, so this column can be
        // added in place. See the doc comment above.
        _UpgradeStep(4, () => _addColumnOnce(m, channels, channels.topic)),
        _UpgradeStep(
            5, () => _addColumnOnce(m, channels, channels.isPersonalSpace)),
        _UpgradeStep(
            6, () => _addColumnOnce(m, channels, channels.dmParticipantId)),
        _UpgradeStep(7, () => _addColumnOnce(m, channels, channels.opCursor)),
        _UpgradeStep(8, () => _addColumnOnce(m, channels, channels.position)),
        _UpgradeStep(9, () => _addColumnOnce(m, messages, messages.replyToId)),
        _UpgradeStep(
            10, () => _addColumnOnce(m, channels, channels.parentMessageId)),
        _UpgradeStep(
            11, () => _addColumnOnce(m, messages, messages.failureReason)),
        _UpgradeStep(12, () async {
          await _addColumnOnce(m, channels, channels.categoryId);
          await m.createTable(channelCategories);
        }),
        _UpgradeStep(13, () async {
          await _addColumnOnce(m, messages, messages.forwardedMessageId);
          await _addColumnOnce(m, messages, messages.forwardedChannelId);
          await _addColumnOnce(m, messages, messages.forwardedAuthorId);
          await _addColumnOnce(
              m, messages, messages.forwardedAuthorDisplayName);
          await _addColumnOnce(
              m, messages, messages.forwardedAuthorAvatarUpdatedAt);
          await _addColumnOnce(m, messages, messages.forwardedCreatedAt);
          await _addColumnOnce(m, messages, messages.forwardedContent);
        }),
        _UpgradeStep(
            14, () => _addColumnOnce(m, channels, channels.mentionedSeq)),
        _UpgradeStep(
            15, () => _addColumnOnce(m, channels, channels.slowModeSeconds)),
        _UpgradeStep(
            16, () => _addColumnOnce(m, channels, channels.restricted)),
        _UpgradeStep(
            17, () => _addColumnOnce(m, channels, channels.manuallyUnread)),
        _UpgradeStep(18, () => m.createTable(channelDrafts)),
        _UpgradeStep(19, () => _addColumnOnce(m, channels, channels.joinMuted)),
        _UpgradeStep(
            20, () => _addColumnOnce(m, messages, messages.forwardedRemoved)),
        _UpgradeStep(21, () => m.createTable(pendingAttachments)),
        _UpgradeStep(22, () async {
          await _addColumnOnce(m, channels, channels.createsRooms);
          await _addColumnOnce(m, channels, channels.userLimit);
          await _addColumnOnce(m, channels, channels.roomOwnerId);
          await _addColumnOnce(m, channels, channels.roomLocked);
        }),
        // A table made by the v21 step above already has the column.
        _UpgradeStep(
          23,
          minFrom: 21,
          () => _addColumnOnce(
              m, pendingAttachments, pendingAttachments.mentionReply),
        ),
        _UpgradeStep(24,
            () => _addColumnOnce(m, channels, channels.defaultNotification)),
        _UpgradeStep(25, () => m.createTable(canvasPersonalLayouts)),
        // v2's null display names and the pre-op-stream epoch are both
        // unreachable by a keyset sync. See the doc comment above.
        _UpgradeStep(7, () async {
          await m.deleteTable(messages.actualTableName);
          await m.createTable(messages);
          await m.database.customStatement('UPDATE channels SET cursor = 0');
        }),
        // After the v7 rebuild: dropping the messages table drops its indexes.
        _UpgradeStep(26, () async {
          for (final index in [
            messagesChannelSeq,
            messagesAuthor,
            messagesPending,
            messagesFailed,
          ]) {
            await _createIndexOnce(index);
          }
        }),
        _UpgradeStep(27,
            () => _addColumnOnce(m, messages, messages.linkPreviewsRemoved)),
        _UpgradeStep(
            28, () => _addColumnOnce(m, channels, channels.dmMemberIds)),
        _UpgradeStep(29, () async {
          await _addColumnOnce(m, channels, channels.liveSeq);
          await m.database.customStatement(
              'UPDATE channels SET live_seq = COALESCE((SELECT MAX(seq) FROM messages '
              'WHERE messages.channel_id = channels.id AND seq > 0), cursor)');
        }),
        // The row at a channel's mention cursor is the one mention already known.
        _UpgradeStep(30, () async {
          await _addColumnOnce(m, messages, messages.mentionsMe);
          await m.database.customStatement(
              'UPDATE messages SET mentions_me = 1 WHERE seq > 0 AND seq = '
              '(SELECT mentioned_seq FROM channels WHERE channels.id = messages.channel_id)');
        }),
        _UpgradeStep(
            31,
            () => _addColumnOnce(
                m, channelCategories, channelCategories.parentId)),
        _UpgradeStep(
            32, () => _addColumnOnce(m, channels, channels.roomLobbyId)),
        _UpgradeStep(33, () async {
          await _addColumnOnce(
              m, channelCategories, channelCategories.manageable);
          await _addColumnOnce(
              m, channelCategories, channelCategories.fileable);
        }),
        _UpgradeStep(
            34, () => _addColumnOnce(m, messages, messages.mentionUnsure)),
        _UpgradeStep(35, () async {
          await _addColumnOnce(m, channels, channels.canvasEnabled);
          await _addColumnOnce(m, channels, channels.voiceEnabled);
        }),
        _UpgradeStep(
          36,
          minFrom: 21,
          () => _addColumnOnce(
              m, pendingAttachments, pendingAttachments.attachmentInfo),
        ),
        // An older build that ran in between may have changed whose rows these are.
        _UpgradeStep(37, () async {
          await m.deleteTable(storeOwners.actualTableName);
          await m.createTable(storeOwners);
        }),
        _UpgradeStep(
            38, () => _addColumnOnce(m, channels, channels.privateUnder)),
        // Stepping one message back has the next sync send each newest one again, with what it carries.
        _UpgradeStep(39, () async {
          await _addColumnOnce(m, messages, messages.gist);
          await m.database.customStatement(
              'UPDATE channels SET cursor = MIN(cursor, COALESCE((SELECT MAX(seq) FROM messages '
              'WHERE messages.channel_id = channels.id AND seq > 0) - 1, cursor)) '
              "WHERE kind = 'dm'");
        }),
        _UpgradeStep(40, () async {
          await _addColumnOnce(m, messages, messages.copiedMentions);
          await _addColumnOnce(m, messages, messages.forwardedMentions);
        }),
        _UpgradeStep(41, () async {
          await _addColumnOnce(m, messages, messages.onDiscord);
          await _addColumnOnce(m, messages, messages.sentToDiscord);
          await _addColumnOnce(m, channels, channels.discordSync);
        }),
        // An older build that ran in between signs people out without emptying a table it does not know.
        _UpgradeStep(42, () async {
          await m.deleteTable(savedCopies.actualTableName);
          await m.createTable(savedCopies);
        }),
      ];

  /// How each schema version is reached. Most add a column in place that the
  /// next channel refresh fills in. v3 and v7 drop the message cache and rewind
  /// the cursor instead, because a keyset sync only pages forward and could
  /// never backfill what they fixed (display names, and edits made before the
  /// op log existed).
  @override
  MigrationStrategy get migration => MigrationStrategy(
        onCreate: _create,
        onUpgrade: (m, from, to) async {
          for (final step in _upgradeSteps(m)) {
            if (step.applies(from)) await step.run();
          }
        },
        beforeOpen: (details) async {
          // A browser's file is not encrypted, so what is deleted must not stay readable in it.
          await customStatement('PRAGMA secure_delete = ON');
          // The ids of a send that landed or was discarded have nothing left to retry.
          await customStatement(
            'DELETE FROM pending_attachments WHERE message_id NOT IN '
            '($pendingOrFailedIdsSql)',
          );
        },
      );
}

/// One schema upgrade: runs when the old version is below [before] and at least [minFrom].
class _UpgradeStep {
  _UpgradeStep(this.before, this.run, {this.minFrom = 0});

  final int before;
  final int minFrom;
  final Future<void> Function() run;

  bool applies(int from) => from < before && from >= minFrom;
}
