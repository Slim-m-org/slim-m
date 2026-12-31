// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'package:drift/drift.dart';
import 'package:slimm_api/api.dart' as api;
import 'copied_mentions.dart';
import 'database.dart';
import 'message_gist.dart';
import 'message_store.dart';

/// The row a server-acknowledged message is stored as, shared by
/// [MessageStore.applyMessage] and the batch behind
/// [MessageStore.applyMessages] - which built the identical companion twice
/// until a forward gave them seven more columns to keep in step.
///
/// An absent forward is left untouched rather than written as null, which is
/// the same rule `MessageExtrasController.applyMessage` already follows for
/// reactions, attachments and polls, and for the same reason: a live frame
/// may simply omit what it has nothing to say about. Nothing un-forwards a
/// message - there is no such operation - so "not mentioned" can only mean
/// unchanged. Writing null here instead is what made an edit drop the
/// forwarded card off its own message until the next full resync.
///
/// What the message carries follows that rule too, over the [held] row, unless
/// it is [complete]: a page from the server, which leaves nothing out.
MessagesCompanion rowFor(
  api.Message message, {
  MessageRow? held,
  bool complete = false,
}) {
  final carried = MessageGist.of(message);
  final gist = complete
      ? carried
      : MessageGist.over(MessageGist.decode(held?.gist), carried);
  final row = MessagesCompanion.insert(
    id: message.id,
    channelId: message.channelId,
    authorId: Value(message.authorId),
    authorDisplayName: Value(message.authorDisplayName),
    seq: Value(message.seq),
    content: message.content,
    copiedMentions: Value(encodeMentions(message.copiedMentions)),
    createdAt: message.createdAt,
    editedAt: Value(message.editedAt),
    pending: const Value(false),
    failed: const Value(false),
    replyToId: Value(message.replyToId),
    mentionsMe: Value(message.mentionsMe),
    mentionUnsure: const Value(false),
    gist: Value(gist?.encode()),
    onDiscord:
        Value(message.onDiscord || (!complete && held?.onDiscord == true)),
    sentToDiscord: Value(
      complete
          ? message.sentToDiscord
          : _nextOnDiscord(held?.sentToDiscord, message.sentToDiscord),
    ),
  );
  final withPreviews = message.linkPreviewsRemoved
      ? row.copyWith(linkPreviewsRemoved: const Value(true))
      : row;
  final forwarded = message.forwarded;
  if (forwarded == null) return withPreviews;
  return withPreviews.copyWith(
    forwardedMessageId: Value(forwarded.messageId),
    forwardedChannelId: Value(forwarded.channelId),
    forwardedAuthorId: Value(forwarded.authorId),
    forwardedAuthorDisplayName: Value(forwarded.authorDisplayName),
    forwardedAuthorAvatarUpdatedAt: Value(forwarded.authorAvatarUpdatedAt),
    forwardedCreatedAt: Value(forwarded.createdAt),
    forwardedContent: Value(forwarded.content),
    forwardedMentions: Value(encodeMentions(forwarded.copiedMentions)),
    forwardedRemoved: Value(forwarded.removed),
  );
}

/// A frame may leave it out, and the answer to a send can come after the news
/// that Discord has it.
api.DiscordReply? _nextOnDiscord(
    api.DiscordReply? held, api.DiscordReply? said) {
  final isOvertaken =
      held == api.DiscordReply.sent && said == api.DiscordReply.waiting;
  return isOvertaken ? held : said ?? held;
}

/// [MessageStore.removeForwardSnapshot]'s body, split out to keep that file under its budget.
Future<void> removeForwardSnapshot(SlimmDatabase db, String messageId) async {
  await (db.update(db.messages)..where((m) => m.id.equals(messageId))).write(
    const MessagesCompanion(
      forwardedRemoved: Value(true),
      forwardedContent: Value(''),
      forwardedMentions: Value(null),
      forwardedAuthorId: Value(null),
      forwardedAuthorDisplayName: Value(null),
      forwardedAuthorAvatarUpdatedAt: Value(null),
    ),
  );
}

/// Writes an edit over a held row unless the row's own edit stamp is newer.
/// An op carries no mention flag, so a held mention becomes unsure until the server's mention marker settles it.
Future<void> writeEdit(
  SlimmDatabase db,
  String messageId,
  String content,
  int? editedAt,
  List<api.CopiedMention> mentions,
) async {
  final update = db.update(db.messages)..where((m) => m.id.equals(messageId));
  if (editedAt != null) {
    update.where((m) =>
        m.editedAt.isNull() | m.editedAt.isSmallerOrEqualValue(editedAt));
  }
  await update.write(
    MessagesCompanion.custom(
      content: Variable(content),
      copiedMentions: Variable(encodeMentions(mentions)),
      editedAt: Variable(editedAt),
      mentionsMe: const Constant(false),
      mentionUnsure: db.messages.mentionsMe | db.messages.mentionUnsure,
    ),
  );
}

/// Rewrites what a held row carries; a message not held is skipped.
Future<void> changeGist(
  SlimmDatabase db,
  String messageId,
  MessageGist? Function(MessageGist? held) change,
) =>
    db.transaction(() async {
      final query = db.select(db.messages)
        ..where((m) => m.id.equals(messageId));
      final row = await query.getSingleOrNull();
      if (row == null) return;
      final next = change(MessageGist.decode(row.gist))?.encode();
      if (next == row.gist) return;
      await (db.update(db.messages)..where((m) => m.id.equals(messageId)))
          .write(MessagesCompanion(gist: Value(next)));
    });

/// Whether a channel row exists locally.
Future<bool> hasChannel(SlimmDatabase db, String channelId) async {
  final row = await (db.select(db.channels)
        ..where((c) => c.id.equals(channelId)))
      .getSingleOrNull();
  return row != null;
}

/// Whether any row is held under [messageId], delivered or not.
Future<bool> hasRow(SlimmDatabase db, String messageId) async {
  final row = await (db.select(db.messages)
        ..where((m) => m.id.equals(messageId)))
      .getSingleOrNull();
  return row != null;
}

/// Whether [messageId] is held for [channelId], however far outside the watched window.
Future<bool> hasMessage(
  SlimmDatabase db,
  String channelId,
  String messageId,
) async {
  final row = await (db.select(db.messages)
        ..where((m) => m.channelId.equals(channelId) & m.id.equals(messageId)))
      .getSingleOrNull();
  return row != null;
}
