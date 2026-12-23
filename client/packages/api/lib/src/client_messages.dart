// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:async';
import 'models.dart';
import 'client.dart';
import 'client_transport.dart';

/// The whole `messages` tag: sending, reading, editing, deleting,
/// full-text search and reactions.
///
/// The first three used to sit in `client.dart` and the rest here, which
/// was a line-count boundary rather than a real one.
extension SlimmApiMessages on SlimmApi {
  /// History, newest first. Pass the smallest `seq` already held as [before] to
  /// page backwards. [around] reads the page centred on that `seq` instead and
  /// is never combined with [before].
  Future<List<Message>> listMessages(
    String channelId, {
    int? before,
    int? around,
    int? limit,
  }) async =>
      (await listMessagePage(
        channelId,
        before: before,
        around: around,
        limit: limit,
      ))
          .messages;

  /// [listMessages] with the raw item count and oldest raw seq, which paging
  /// decisions must use because an unreadable item is missing from the list.
  Future<MessagePage> listMessagePage(
    String channelId, {
    int? before,
    int? around,
    int? limit,
  }) async {
    final query = <String, String>{
      if (before != null) 'before': '$before',
      if (around != null) 'around': '$around',
      if (limit != null) 'limit': '$limit',
    };
    final json = await send(
      'GET',
      '/channels/$channelId/messages',
      query: query.isEmpty ? null : query,
    );
    return parseMessagePage(json as List<dynamic>);
  }

  /// Fetches one message, enriched exactly like a page from [listMessages] -
  /// for a message outside the currently loaded window, such as jumping to a
  /// reply or a search result. A channel the caller cannot see answers 404,
  /// the same as a message that never existed.
  Future<Message> getMessage({
    required String channelId,
    required String messageId,
  }) async {
    final json = await send('GET', '/channels/$channelId/messages/$messageId');
    return Message.fromJson(json as Map<String, dynamic>);
  }

  /// Sends a message. [id] must be a client-generated UUIDv7 and makes the send
  /// idempotent, so retrying an uncertain send is always safe. [attachmentIds]
  /// are hex sha256 ids already uploaded through [SlimmApi.uploadAttachment],
  /// in display order; a non-empty list needs ATTACH_FILES in addition to
  /// SEND_MESSAGES. [replyToId] must already name a message in this same
  /// channel (live or deleted) or the send is refused. [mentionReply] decides
  /// whether the replied-to author is also mentioned; it only goes on the wire
  /// for a reply.
  ///
  /// [forwardedFromId] may name a message in any channel the sender can see,
  /// but it must be live: forwarding copies the text, so a deleted original
  /// is refused rather than republished. Only the id goes over the wire - the
  /// server reads the original's author, timestamp and text itself, so a
  /// forward can never be dressed up as something the original never said.
  /// [content] is then the sender's own note and may be empty.
  Future<Message> sendMessage({
    required String channelId,
    required String id,
    required String content,
    List<String> attachmentIds = const [],
    List<String> spoilerAttachmentIds = const [],
    String? replyToId,
    bool mentionReply = true,
    String? forwardedFromId,
  }) async {
    final json = await send(
      'POST',
      '/channels/$channelId/messages',
      body: {
        'id': id,
        'content': content,
        if (attachmentIds.isNotEmpty) 'attachment_ids': attachmentIds,
        if (spoilerAttachmentIds.isNotEmpty)
          'spoiler_attachment_ids': spoilerAttachmentIds,
        if (replyToId != null) ...{
          'reply_to_id': replyToId,
          'mention_reply': mentionReply,
        },
        if (forwardedFromId != null) 'forwarded_from_id': forwardedFromId,
      },
    );
    return Message.fromJson(json as Map<String, dynamic>);
  }

  Future<Message> editMessage({
    required String channelId,
    required String messageId,
    required String content,
  }) async {
    final json = await send(
      'PATCH',
      '/channels/$channelId/messages/$messageId',
      body: {'content': content},
    );
    return Message.fromJson(json as Map<String, dynamic>);
  }

  /// Soft-deletes a message. Allowed for the author, or a member with
  /// MANAGE_MESSAGES. Deleting an already-deleted message is not an error.
  Future<void> deleteMessage({
    required String channelId,
    required String messageId,
  }) =>
      send(
        'DELETE',
        '/channels/$channelId/messages/$messageId',
        expectNoContent: true,
      );

  /// Soft-deletes several messages in one act, requiring MANAGE_MESSAGES in
  /// the channel.
  ///
  /// Ids already deleted are skipped rather than refused, but nothing at all is
  /// deleted unless every id resolves to a message in this channel - so a
  /// batch with one bad id leaves the channel untouched rather than half
  /// purged. At most 64 per call; the server refuses more rather than
  /// truncating, so a caller with a longer list has to chunk it and decide for
  /// itself what a partial failure means.
  ///
  /// Each message deleted arrives separately over the WebSocket as
  /// `message.deleted`, not as one aggregate frame.
  Future<void> bulkDeleteMessages({
    required String channelId,
    required List<String> messageIds,
  }) =>
      send(
        'POST',
        '/channels/$channelId/messages/bulk-delete',
        body: {'message_ids': messageIds},
        expectNoContent: true,
      );

  /// Soft-deletes one author's recent messages in a channel, requiring
  /// MANAGE_MESSAGES: the raid-response shape, naming an author and a time
  /// window instead of up to 64 explicit ids.
  ///
  /// [windowMinutes] must be between 1 and 1440 (24 hours). If more than 64
  /// messages match, the server refuses the whole request rather than
  /// truncating it, so a caller whose window is too wide has to narrow it and
  /// retry - the same rule [bulkDeleteMessages] already keeps for its own cap.
  Future<void> bulkDeleteMessagesByAuthor({
    required String channelId,
    required String authorId,
    required int windowMinutes,
  }) =>
      send(
        'POST',
        '/channels/$channelId/messages/bulk-delete-by-author',
        body: {'author_id': authorId, 'window_minutes': windowMinutes},
        expectNoContent: true,
      );

  /// Full-text searches a channel's live messages. [q] reaches FTS5 close to
  /// as-is, so its mini query language (`AND`/`OR`/`NOT`, `"phrase"`, a
  /// trailing `*` prefix) is available; it is optional now, since the
  /// Slack-style operators below can carry a search on their own, but the
  /// server refuses a request with none of [q], [from], [inChannel], [has],
  /// [mentions], [pinned], [afterDate] or [beforeDate] set. Results are permission-filtered and
  /// keyset paginated on `seq` exactly like [SlimmApi.listMessages].
  ///
  /// [from] narrows to one author's exact username. [inChannel] searches a
  /// named channel instead of [channelId]; a name that does not exist, or
  /// resolves only to channels this caller cannot view, answers with an
  /// empty list rather than an error, so it is never a way to learn a
  /// hidden channel exists. [has] is one or more of `attachment`, `image`,
  /// `video`, `voice`, `file`, `link`, `embed` and `poll`, comma-separated,
  /// all required. [mentions] keeps direct `@username` mentions of one
  /// person, and [pinned] pinned (or unpinned) messages. [afterDate]/
  /// [beforeDate] are `YYYY-MM-DD`: `afterDate` is inclusive of the named
  /// day, `beforeDate` excludes it, both UTC days; [afterMs]/[beforeMs] are
  /// the same bounds as instants, for the searcher's own local days.
  /// [beforeId] is the last hit of the previous page.
  Future<List<Message>> searchMessages(
    String channelId, {
    String? q,
    int? before,
    int? limit,
    String? from,
    String? inChannel,
    String? has,
    String? mentions,
    bool? pinned,
    String? afterDate,
    String? beforeDate,
    int? afterMs,
    int? beforeMs,
    String? beforeId,
  }) async {
    final query = _searchQuery(
      q: q,
      before: before,
      limit: limit,
      from: from,
      inChannel: inChannel,
      has: has,
      mentions: mentions,
      pinned: pinned,
      afterDate: afterDate,
      beforeDate: beforeDate,
      afterMs: afterMs,
      beforeMs: beforeMs,
      beforeId: beforeId,
    );
    final json = await send(
      'GET',
      '/channels/$channelId/messages/search',
      query: query,
    );
    return parseMessagePage(json as List<dynamic>).messages;
  }

  /// [searchMessages], scoped to every channel the caller can view instead
  /// of one named by a path. Same query language, same operators
  /// ([q]/[from]/[inChannel]/[has]/[afterDate]/[beforeDate], the same
  /// at-least-one-set rule), same permission filtering, same keyset
  /// pagination - only the default scope differs: with no [inChannel], this
  /// searches every channel `VIEW_CHANNEL` grants rather than one path
  /// channel, DMs excluded the same way `GET /channels` excludes them. Both
  /// ask for the live threads too; see [Message.threadParentChannelId].
  Future<List<Message>> searchAllMessages({
    String? q,
    int? before,
    int? limit,
    String? from,
    String? inChannel,
    String? has,
    String? mentions,
    bool? pinned,
    String? afterDate,
    String? beforeDate,
    int? afterMs,
    int? beforeMs,
    String? beforeId,
  }) async {
    final query = _searchQuery(
      q: q,
      before: before,
      limit: limit,
      from: from,
      inChannel: inChannel,
      has: has,
      mentions: mentions,
      pinned: pinned,
      afterDate: afterDate,
      beforeDate: beforeDate,
      afterMs: afterMs,
      beforeMs: beforeMs,
      beforeId: beforeId,
    );
    final json = await send('GET', '/search/messages', query: query);
    return parseMessagePage(json as List<dynamic>).messages;
  }

  /// Reacts to a message with one [emoji]. Idempotent: reacting twice with
  /// the same emoji leaves one reaction. [emoji] is user content, never
  /// chrome, so it is a plain runtime string rather than a literal in source.
  ///
  /// The server keys the reaction on the string, not on a codepoint: it takes
  /// any non-empty run under 64 bytes (`MAX_EMOJI_BYTES`, `store/reactions.rs`)
  /// and hands it back verbatim in every summary. So one of the deployment's
  /// own emoji rides here as its `:shortcode:`, at most 34 bytes, and the
  /// colons stay unescaped in the path because they are legal there.
  Future<void> addReaction({
    required String messageId,
    required String emoji,
  }) =>
      send(
        'PUT',
        '/messages/$messageId/reactions/${Uri.encodeComponent(emoji)}',
        expectNoContent: true,
      );

  /// Removes the caller's own reaction of one [emoji] from a message.
  /// Idempotent: removing a reaction that is not there succeeds, since the
  /// caller's intent already holds.
  Future<void> removeReaction({
    required String messageId,
    required String emoji,
  }) =>
      send(
        'DELETE',
        '/messages/$messageId/reactions/${Uri.encodeComponent(emoji)}',
        expectNoContent: true,
      );

  /// Who left [emoji] on a message, oldest first, as the caller may see them:
  /// a reactor the caller has blocked is left out, exactly as the tally leaves
  /// them out of the count. [after] is a previous page's `nextCursor`.
  Future<ReactionUsersPage> listReactionUsers({
    required String messageId,
    required String emoji,
    int? limit,
    String? after,
  }) async {
    final json = await send(
      'GET',
      '/messages/$messageId/reactions/${Uri.encodeComponent(emoji)}',
      query: {
        if (limit != null) 'limit': '$limit',
        if (after != null) 'after': after,
      },
    );
    return ReactionUsersPage.fromJson(json as Map<String, dynamic>);
  }

  /// Runs the fenced code block at [blockIndex] in a message and shares the
  /// result: unlike [runModuleCommand], the output is stored against the block
  /// and broadcast, so everyone viewing the message sees it inline without
  /// rerunning. Requires being able to view the message's channel and holding
  /// the command's declared permission.
  Future<RunModuleCommandResult> runCodeBlock({
    required String messageId,
    required int blockIndex,
    required String moduleId,
    required String command,
    required String input,
  }) async {
    final json = await send(
      'POST',
      '/messages/$messageId/blocks/$blockIndex/run',
      body: {'module_id': moduleId, 'command': command, 'input': input},
    );
    return decodeShape(
      json,
      'POST /messages/$messageId/blocks/$blockIndex/run',
      RunModuleCommandResult.fromJson,
    );
  }

  /// Pins a message. Idempotent: pinning an already-pinned message leaves the
  /// original pin's timestamp and pinner in place. Requires MANAGE_MESSAGES,
  /// evaluated in this channel specifically.
  Future<void> pinMessage({
    required String channelId,
    required String messageId,
  }) =>
      send(
        'PUT',
        '/channels/$channelId/messages/$messageId/pin',
        expectNoContent: true,
      );

  /// Unpins a message. Idempotent: unpinning a message that is not pinned
  /// succeeds, since the caller's intent already holds either way.
  Future<void> unpinMessage({
    required String channelId,
    required String messageId,
  }) =>
      send(
        'DELETE',
        '/channels/$channelId/messages/$messageId/pin',
        expectNoContent: true,
      );

  /// Removes the link-preview cards from one message, for everyone. Allowed to
  /// the author, or to a member holding MANAGE_MESSAGES in the channel. There
  /// is no way back, and a repeat succeeds.
  Future<void> removeMessageLinkPreviews({
    required String channelId,
    required String messageId,
  }) =>
      send(
        'DELETE',
        '/channels/$channelId/messages/$messageId/link-previews',
        expectNoContent: true,
      );

  /// Keeps a message in the caller's own saved list. Idempotent: saving
  /// something already saved leaves the original `savedAt` alone rather than
  /// moving it to the top, so a double tap cannot reorder the list.
  ///
  /// Private throughout - unlike a pin, this needs only the VIEW_CHANNEL that
  /// let them read the message, and nobody else can see the result. A message
  /// in a channel the caller cannot see is a 404 rather than a 403, so this
  /// cannot probe for one.
  Future<void> saveMessage(String messageId) =>
      send('PUT', '/messages/$messageId/save', expectNoContent: true);

  /// Removes a message from the caller's own saved list. Idempotent, and
  /// never refused: somebody removed from a channel must still be able to
  /// clear their own list of it, and a save whose message has since been
  /// deleted is exactly the entry they most want gone.
  Future<void> unsaveMessage(String messageId) =>
      send('DELETE', '/messages/$messageId/save', expectNoContent: true);

  /// The caller's own saved messages, newest save first.
  ///
  /// Filtered by what they can see now rather than when they saved it: an
  /// entry whose channel they can no longer view is left out, though the
  /// entry itself is kept server-side in case access returns.
  Future<List<SavedMessage>> listSavedMessages() async {
    final json = await send('GET', '/saved');
    return (json as List<dynamic>)
        .map((s) => SavedMessage.fromJson(s as Map<String, dynamic>))
        .toList(growable: false);
  }

  /// A channel's pinned messages, newest pin first. Requires only
  /// VIEW_CHANNEL.
  Future<List<PinnedMessage>> listPinnedMessages(String channelId) async {
    final json = await send('GET', '/channels/$channelId/pins');
    return (json as List<dynamic>)
        .map((p) => PinnedMessage.fromJson(p as Map<String, dynamic>))
        .toList(growable: false);
  }

  /// Every version a message has held, oldest first, ending with its current
  /// content. Requires only VIEW_CHANNEL, the same as reading the message; a
  /// deleted, absent, or wrong-channel message answers 404.
  Future<List<MessageRevision>> getMessageHistory(
    String channelId,
    String messageId,
  ) async {
    final json = await send(
      'GET',
      '/channels/$channelId/messages/$messageId/history',
    );
    return (json as List<dynamic>)
        .map((r) => MessageRevision.fromJson(r as Map<String, dynamic>))
        .toList(growable: false);
  }

  /// Sends a message that carries a poll. Idempotent by [id] exactly like
  /// [SlimmApi.sendMessage], and gated the same way (view plus send in this
  /// channel). [options] needs between 2 and 4 entries. [closeAt] (unix
  /// milliseconds), if given, is when the server starts refusing votes.
  Future<Message> sendPollMessage({
    required String channelId,
    required String id,
    required String question,
    required List<String> options,
    String? content,
    int? closeAt,
    bool ranked = false,
  }) async {
    final json = await send(
      'POST',
      '/channels/$channelId/messages/polls',
      body: {
        'id': id,
        'question': question,
        'options': options,
        if (content != null) 'content': content,
        if (closeAt != null) 'close_at': closeAt,
        if (ranked) 'ranked': true,
      },
    );
    return Message.fromJson(json as Map<String, dynamic>);
  }

  /// Launches an installed module's app into [channelId] as a message.
  /// Idempotent by [id] exactly like [SlimmApi.sendMessage], and gated the same
  /// way (view plus send in this channel), plus the caller must currently be
  /// able to reach the app. The returned message carries an `appSurface`; its
  /// interactive state is then the shared code run at block 0.
  Future<Message> launchAppMessage({
    required String channelId,
    required String id,
    required String moduleId,
    required String command,
    String? content,
  }) async {
    final json = await send(
      'POST',
      '/channels/$channelId/messages/apps',
      body: {
        'id': id,
        'module_id': moduleId,
        'command': command,
        if (content != null) 'content': content,
      },
    );
    return Message.fromJson(json as Map<String, dynamic>);
  }

  /// Ends the caller's own poll now. One that is over already stays as it is.
  Future<void> endPoll(String messageId) =>
      send('POST', '/messages/$messageId/polls/end', expectNoContent: true);

  /// Casts or changes the caller's vote on a message's poll: one vote per
  /// user, so a second call replaces the first rather than adding to it.
  /// Requires viewing the channel plus SEND_MESSAGES there, and is refused
  /// once the poll's close time has passed. Pass [option] on an ordinary
  /// poll and [ranking] (positions best first) on a ranked one.
  Future<void> votePoll({
    required String messageId,
    int? option,
    List<int>? ranking,
  }) =>
      send(
        'PUT',
        '/messages/$messageId/polls/vote',
        body: {
          if (option != null) 'option': option,
          if (ranking != null) 'ranking': ranking,
        },
        expectNoContent: true,
      );
}

/// The query string both search routes share, so a new operator is added once.
Map<String, String> _searchQuery({
  String? q,
  int? before,
  int? limit,
  String? from,
  String? inChannel,
  String? has,
  String? mentions,
  bool? pinned,
  String? afterDate,
  String? beforeDate,
  int? afterMs,
  int? beforeMs,
  String? beforeId,
}) =>
    {
      if (q != null) 'q': q,
      if (before != null) 'before': '$before',
      if (limit != null) 'limit': '$limit',
      if (from != null) 'from': from,
      if (inChannel != null) 'in': inChannel,
      if (has != null) 'has': has,
      if (mentions != null) 'mentions': mentions,
      if (pinned != null) 'pinned': '$pinned',
      if (afterDate != null) 'after_date': afterDate,
      if (beforeDate != null) 'before_date': beforeDate,
      if (afterMs != null) 'after_ms': '$afterMs',
      if (beforeMs != null) 'before_ms': '$beforeMs',
      if (beforeId != null) 'before_id': beforeId,
      'include_threads': 'true',
    };
