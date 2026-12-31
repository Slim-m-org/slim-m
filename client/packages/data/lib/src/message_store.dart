// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Writing to and reading from the local store.
library;

import 'package:drift/drift.dart';
import 'package:slimm_api/api.dart' as api;

import 'database.dart';
import 'message_dto.dart';
import 'message_store_channel_reads.dart';
import 'transcript_query.dart';
import 'message_store_batch.dart' as batch_impl;
import 'message_store_channels.dart' as channels_impl;
import 'message_store_cursors.dart' as cursors_impl;
import 'message_store_drafts.dart' as drafts_impl;
import 'message_store_pending_attachments.dart' as pending_impl;
import 'message_store_recent_ops.dart';
import 'message_store_retention.dart' as retention_impl;
import 'message_store_recovery.dart' as recovery_impl;
import 'message_store_rows.dart' as rows_impl;
import 'message_store_saved.dart';
import 'message_store_cursors.dart' show CursorAdvance, ReadMarker;

export 'message_store_authorship.dart';
export 'message_store_cursors.dart' show CursorAdvance;
export 'message_store_inbox.dart';
export 'message_store_recovery.dart'
    show failInterruptedSends, interruptedSendReason;

/// The local store's read and write surface.
///
/// Every write path in the app goes through here, which is what makes the two
/// delivery routes (live WebSocket push and REST catch-up) safe to interleave:
/// they can arrive in any order, repeat each other, or overlap, and the result
/// is the same.
class MessageStore {
  MessageStore(this.db);

  final SlimmDatabase db;

  /// Told the ids of messages whose rows were deleted, so what is cached for
  /// them elsewhere on disk can go too.
  void Function(List<String> messageIds)? onMessagesDropped;

  /// The edits and deletes applied so far, which an older copy must not undo.
  final recentOps = RecentOps();

  /// Per channel, the seq a first write started its cursor above; see [cursorCovers].
  final cursorStartedAbove = <String, int>{};

  /// Whether [cursor] passing [seq] means that message was delivered or deleted.
  bool cursorCovers(String channelId, int cursor, int seq) =>
      cursors_impl.cursorCovers(this, channelId, cursor, seq);

  // --- Reads ---

  /// Watches the newest [limit] messages in a channel, oldest first, as the UI
  /// renders them, with pending sends after every delivered one.
  ///
  /// The window is the *newest* rows, never the oldest: an ascending order
  /// under the limit pins the transcript to the first rows ever synced and the
  /// read marker freezes with it.
  ///
  /// Pending sorts last: a local-only row carries `seq` 0, the lowest value, so
  /// the ordering has to rank it ahead of `seq` and before the limit, or a
  /// channel holding a full window of delivered rows would cut an unsent
  /// message off the end.
  Stream<List<Message>> watchChannel(String channelId, {int limit = 200}) {
    return channelTranscript(db, channelId, limit)
        .watch()
        .distinct(_sameRows)
        .map(
          (rows) => rows.reversed.map((r) => r.toDto()).toList(growable: false),
        );
  }

  /// Drift re-selects on any write to `messages`, other channels' included;
  /// rows compare by value, so an unchanged window is dropped before it is
  /// converted or rebuilt.
  static bool _sameRows(List<MessageRow> a, List<MessageRow> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// [watchChannel]'s own query and ordering, fetched once rather than
  /// watched. For a caller that only needs a single snapshot (finding the
  /// caller's own last message to edit, say) opening a live query would mean
  /// a subscription to cancel again with nothing ever built to hold it -
  /// and, in a widget test, a real one left the drift stream machinery's own
  /// zero-duration cleanup timer pending past the test's end.
  Future<List<Message>> channelSnapshot(String channelId,
      {int limit = 200}) async {
    final rows = await channelTranscript(db, channelId, limit).get();
    return rows.reversed.map((r) => r.toDto()).toList(growable: false);
  }

  late final _channels = ChannelReads(db);

  /// The ordinary channel list in rail order, a thread excluded.
  Stream<List<Channel>> watchChannels() => _channels.watchChannels();

  /// [watchChannels], dropping emissions the rail renders identically.
  Stream<List<Channel>> watchRailChannels() => _channels.watchRailChannels();

  /// [watchChannels]'s snapshot, fetched once.
  Future<List<Channel>> allChannels() => _channels.allChannels();

  /// One channel's own row by id, a thread included.
  Stream<Channel?> watchChannelRow(String channelId) =>
      _channels.watchChannelRow(channelId);

  /// [watchChannelRow]'s snapshot, fetched once.
  Future<Channel?> channelRow(String channelId) =>
      _channels.channelRow(channelId);

  /// Whether a channel row exists locally.
  Future<bool> hasChannel(String channelId) =>
      rows_impl.hasChannel(db, channelId);

  /// Whether [messageId] is already held for [channelId] - present at all,
  /// regardless of whether it falls inside whatever window [watchChannel]
  /// currently returns. Used to tell a jump to a message it has already got
  /// apart from one that still needs older history paged in first.
  Future<bool> hasMessage(String channelId, String messageId) =>
      rows_impl.hasMessage(db, channelId, messageId);

  /// How many of [channelId]'s newest rows the transcript must show to include
  /// [messageId], or null where it is not held. A held message can still sit
  /// outside the window [watchChannel] returns, which is what this measures.
  Future<int?> transcriptDepthOf(String channelId, String messageId) =>
      transcriptDepth(db, channelId, messageId);

  /// The oldest delivered `seq` among [channelId]'s newest [rows], or null where
  /// none is held: what a window of that size reaches back to.
  Future<int?> oldestSeqInWindow(String channelId, int rows) =>
      transcriptOldestSeq(db, channelId, rows);

  /// The smallest `seq` among [channelId]'s already-delivered rows, or null
  /// where none are delivered yet. Read straight off the database rather than
  /// off whatever a screen currently has loaded, so a caller can page a
  /// channel's history backwards with no transcript on screen for it at all.
  Future<int?> oldestLocalSeq(String channelId) async {
    final query = db.select(db.messages)
      ..where(
        (m) => m.channelId.equals(channelId) & m.seq.isBiggerThanValue(0),
      )
      ..orderBy([(m) => OrderingTerm(expression: m.seq)])
      ..limit(1);
    final row = await query.getSingleOrNull();
    return row?.seq;
  }

  /// The highest message-op seq applied for a channel, or null where this
  /// client holds no op cursor at all.
  ///
  /// Null and zero are different answers and the caller must keep them apart:
  /// see [Channels.opCursor].
  Future<int?> opCursorFor(String channelId) =>
      cursors_impl.opCursorFor(this, channelId);

  /// The highest message seq applied to a channel, or null when the channel is
  /// not held locally. Zero is a channel held with no messages.
  Future<int?> cursorFor(String channelId) =>
      cursors_impl.cursorFor(this, channelId);

  /// Moves a channel's op cursor forward, or clears it when [seq] is null.
  ///
  /// Monotonic in the same shape [advanceCursor] is, with one difference
  /// that matters: null is a clear, never a lowering to zero. Adopting a
  /// server-reported head is also a forward move, so it goes through here.
  Future<void> setOpCursor(String channelId, int? seq) =>
      cursors_impl.setOpCursor(this, channelId, seq);

  /// Every message currently marked failed, across every channel - what
  /// `SyncController` reads to retry each one once on reconnect, in the order
  /// they were written: the ids sort by time, and so does the index.
  Future<List<Message>> failedMessages() async {
    // A literal, not a bound variable: only a literal lets sqlite use messages_failed.
    final query = db.select(db.messages)
      ..where((m) => m.failed.equalsExp(const Constant(true)));
    final rows = await query.get();
    return rows.map((r) => r.toDto()).toList(growable: false);
  }

  /// How many sends have not reached the server yet, pending or failed.
  Future<int> unsentCount() => recovery_impl.countUnsentSends(this);

  /// Every channel's cursors, for a bundled catch-up request.
  Future<List<api.ScopeCursor>> allCursors() => cursors_impl.allCursors(this);

  // --- Writes ---

  /// Replaces the known channel list, keeping each channel's local cursor and
  /// read marker, which the server's channel list does not carry. The body
  /// lives in `message_store_channels.dart`, alongside [replaceChannels].
  Future<void> upsertChannels(List<api.Channel> channels) =>
      channels_impl.upsertChannels(this, channels);

  /// Replaces the whole known channel list with exactly what the server
  /// returned, pruning any channel (and its cached messages) that dropped
  /// out - a permission revoked live, or a delete this device did not
  /// perform itself. [upsertChannels] must never gain this: a single-channel
  /// call (a rename, a freshly created channel) would wipe every other row.
  /// The body lives in `message_store_channels.dart`.
  ///
  /// [alsoKeep] survives the prune: channels that arrived after [channels] was asked for.
  Future<void> replaceChannels(
    List<api.Channel> channels, {
    Set<String> alsoKeep = const {},
  }) =>
      channels_impl.replaceChannels(this, channels, alsoKeep: alsoKeep);

  /// Applies one message from the server, whichever route it arrived by.
  ///
  /// Idempotent and order-safe: re-applying the same message changes nothing,
  /// and an older copy of a message can never overwrite a newer one, nor bring
  /// back one the server deleted. `message_store_batch.dart` is the single
  /// place those rules live.
  ///
  /// The sync cursor moves as [advance] says; by default only when the message
  /// follows it directly, so a REST answer cannot skip a gap catch-up still owes.
  /// [markRead] also moves the read marker to it in the same write, for a reader
  /// already at the newest message, so the channel never flickers unread.
  Future<void> applyMessage(
    api.Message message, {
    CursorAdvance advance = CursorAdvance.whenContiguous,
    bool markRead = false,
  }) =>
      batch_impl.applyMessagesBatched(
        this,
        [message],
        advance,
        markRead: markRead,
      );

  /// Applies a batch, for catch-up and scroll-back, in one transaction and with
  /// far fewer round trips than a call to [applyMessage] per message. The body
  /// lives in `message_store_batch.dart`; the same idempotency and ordering
  /// rules [applyMessage] enforces are applied there, [advance] included.
  Future<void> applyMessages(
    Iterable<api.Message> messages, {
    CursorAdvance advance = CursorAdvance.whenContiguous,
  }) =>
      batch_impl.applyMessagesBatched(this, messages, advance, complete: true);

  /// Makes [page] the only delivered rows held from seq [from] through
  /// [through], in one write, so a reader never sees the span without its rows.
  Future<void> replaceHeld(
    String channelId,
    List<api.Message> page, {
    required int from,
    required int through,
  }) =>
      batch_impl.replaceHeldBatched(
        this,
        channelId,
        page,
        from: from,
        through: through,
      );

  /// Drops a channel's cached messages and rewinds its cursor. Used when the
  /// server answers catch-up with `reset`, meaning the gap was too large to
  /// stream and local state cannot be trusted. Only server-confirmed rows are
  /// dropped: `markFailed` also sets `pending:false`, so a failed send must be
  /// excluded here too or it is destroyed instead of kept for retry.
  Future<void> resetChannel(String channelId) async {
    await db.transaction(() async {
      await (db.delete(db.messages)
            ..where((m) =>
                m.channelId.equals(channelId) &
                m.pending.equals(false) &
                m.failed.equals(false)))
          .go();
      await (db.update(db.channels)..where((c) => c.id.equals(channelId)))
          .write(const ChannelsCompanion(
        cursor: Value(0),
        liveSeq: Value(null),
        mentionedSeq: Value(0),
        opCursor: Value(null),
      ));
    });
    cursorStartedAbove.remove(channelId);
  }

  /// Drops a channel this account deleted server-side, along with its
  /// cached messages. [upsertChannels] only ever inserts or updates, so a
  /// channel removed on the server would otherwise sit in the local list
  /// forever; this is the direct path for one already-known id.
  /// [replaceChannels] is the other, for a full server refresh.
  Future<void> removeChannel(String channelId) async {
    final dropped = await db.transaction(() async {
      final ids = <String>[];
      for (final threadId
          in await channels_impl.threadIdsUnder(db, [channelId])) {
        ids.addAll(await channels_impl.deleteChannelRows(db, threadId));
      }
      ids.addAll(await channels_impl.deleteChannelRows(db, channelId));
      await dropUnheldSavedCopies(db);
      return ids;
    });
    onMessagesDropped?.call(dropped);
  }

  /// Drops everything this device has cached: every channel, every message,
  /// every cursor and read marker, including pending sends.
  ///
  /// Unlike [resetChannel] this keeps nothing at all, because it is called when
  /// the cached data stops belonging to whoever is about to use the app: a sign
  /// out, an account deletion, or a switch to a different server. A pending
  /// send is the previous account's unsent message and must go with the rest,
  /// which is exactly why this cannot be built out of [resetChannel].
  Future<void> clear() async {
    await db.transaction(() async {
      await db.delete(db.messages).go();
      await db.delete(db.channels).go();
      await db.delete(db.channelCategories).go();
      // Drafts: the one thing here nobody else has a copy of. See clear's doc.
      await db.delete(db.channelDrafts).go();
      await db.delete(db.canvasPersonalLayouts).go();
      await db.delete(db.pendingAttachments).go();
      await db.delete(db.savedCopies).go();
    });
    recentOps.clear();
    cursorStartedAbove.clear();
  }

  /// Every channel's unsent composer text, as a map, or none when the store is not [owner]'s.
  Future<Map<String, String>> drafts({String? owner}) =>
      drafts_impl.drafts(this, owner: owner);

  /// Saves [text] as [channelId]'s draft, or deletes the row when it is empty; nothing when the store is not [owner]'s.
  Future<void> saveDraft(
    String channelId,
    String text, {
    required int now,
    String? owner,
  }) =>
      drafts_impl.saveDraft(this, channelId, text, now, owner: owner);

  /// Records a message the user just sent, before the server has seen it, so it
  /// appears immediately. Replaced in place by [applyMessage] on acknowledgement
  /// because both are keyed by the same client-generated id. [authorDisplayName]
  /// names the sender while no profile of theirs has loaded. [toDiscord] stays
  /// on the row for every retry.
  Future<void> addPending({
    required String id,
    required String channelId,
    required String authorId,
    required String content,
    String? authorDisplayName,
    String? replyToId,
    bool mentionReply = true,
    bool toDiscord = false,
    List<String> attachmentIds = const [],
    List<String> spoilerIds = const [],
    List<api.Attachment> attachmentInfo = const [],
  }) async {
    await pending_impl.savePendingAttachments(
      this,
      id,
      attachmentIds,
      spoilerIds,
      mentionReply: mentionReply || replyToId == null,
      info: attachmentInfo,
    );
    await db.into(db.messages).insertOnConflictUpdate(
          MessagesCompanion.insert(
            id: id,
            channelId: channelId,
            authorId: Value(authorId),
            authorDisplayName: Value.absentIfNull(authorDisplayName),
            content: content,
            createdAt: DateTime.now().millisecondsSinceEpoch,
            pending: const Value(true),
            failed: const Value(false),
            failureReason: const Value(null),
            replyToId: Value(replyToId),
            sentToDiscord: Value(toDiscord ? api.DiscordReply.waiting : null),
          ),
        );
  }

  /// Marks a pending send as failed so the UI can offer a retry, naming why
  /// so a retry against the same doomed content is not the user's only clue.
  /// The row is kept rather than dropped, so nothing typed is silently lost.
  ///
  /// Only a row still pending: a request can fail after the server stored the
  /// message, and the copy fan-out already delivered must not read as unsent.
  /// With [staysHere] a retry no longer sends it to Discord.
  Future<void> markFailed(
    String id, {
    required String reason,
    bool staysHere = false,
  }) async {
    await (db.update(db.messages)
          ..where((m) => m.id.equals(id) & m.pending.equals(true)))
        .write(MessagesCompanion(
      pending: const Value(false),
      failed: const Value(true),
      failureReason: Value(reason),
      sentToDiscord: staysHere ? const Value(null) : const Value.absent(),
    ));
  }

  /// Drops a message the server deleted (an op, a live frame, this device's own
  /// delete call) and remembers it, so a late copy is not stored again.
  Future<void> discard(String id) => _drop(id, serverDeleted: true);

  /// Drops a pending or failed send the user chose not to keep. Not remembered:
  /// a send that did reach the server still arrives through sync.
  Future<void> discardUnsent(String id) => _drop(id, serverDeleted: false);

  Future<void> _drop(String id, {required bool serverDeleted}) async {
    await pending_impl.forgetPendingAttachments(this, id);
    await cursors_impl.discardRowHelper(this, id, serverDeleted: serverDeleted);
    onMessagesDropped?.call([id]);
  }

  /// The attachment ids a send was queued with, for a retry to carry again.
  Future<List<String>> pendingAttachmentIds(String id) =>
      pending_impl.pendingAttachmentIds(this, id);

  /// What a queued send's files were, for Edit to restage them.
  Future<List<api.Attachment>> pendingAttachmentInfo(String id) =>
      pending_impl.pendingAttachmentInfo(this, id);

  /// False only when a queued reply opted out of mentioning its author.
  Future<bool> pendingMentionReply(String id) =>
      pending_impl.pendingMentionReply(this, id);

  /// Which of [pendingAttachmentIds] were queued as spoilers.
  Future<List<String>> pendingSpoilerIds(String id) =>
      pending_impl.pendingAttachmentIds(this, id, spoilersOnly: true);

  /// Applies an edit to a message already held, and does nothing else.
  ///
  /// Three things it deliberately does not do, because each is a one-word
  /// mistake with no symptom until much later: it never inserts, so an edit
  /// for a message this client does not hold is dropped rather than
  /// materialised as a row with no `seq`; it never writes `seq`, which
  /// belongs to the message stream and not to this one; and it never advances
  /// the message cursor, which would skip whatever sits between.
  ///
  /// An edit older than the one the row already holds is dropped: a catch-up
  /// op can be written after a newer live edit landed.
  Future<void> applyEdit(
    String messageId,
    String content,
    int? editedAt, {
    List<api.CopiedMention> mentions = const [],
  }) async {
    recentOps.edited(messageId, content, editedAt, mentions);
    await rows_impl.writeEdit(db, messageId, content, editedAt, mentions);
    await editSavedCopy(db, messageId, content, editedAt, mentions);
  }

  /// Applies a live edit: written over a row already held, and only remembered
  /// for one that is not, so the copy that later brings the row carries it.
  /// Inserting instead would leave a lone old row for history to page from.
  Future<void> applyEdited(api.Message message) async {
    recentOps.edited(
      message.id,
      message.content,
      message.editedAt,
      message.copiedMentions,
    );
    await editSavedCopy(
      db,
      message.id,
      message.content,
      message.editedAt,
      message.copiedMentions,
    );
    if (!await rows_impl.hasRow(db, message.id)) return;
    await applyMessage(message);
  }

  /// Clears a forward's snapshot once its original was removed; the note stays.
  Future<void> removeForwardSnapshot(String messageId) async {
    await rows_impl.removeForwardSnapshot(db, messageId);
    await removeSavedForward(db, messageId);
  }

  /// Hides a message's link-preview cards for good; a message not held is skipped.
  Future<void> markLinkPreviewsRemoved(String messageId) =>
      (db.update(db.messages)..where((m) => m.id.equals(messageId)))
          .write(const MessagesCompanion(linkPreviewsRemoved: Value(true)));

  /// Mirrors the server's read marker.
  Future<void> setReadMarker(
    String channelId,
    int seq, {
    bool? manuallyUnread,
  }) =>
      cursors_impl.setReadMarker(
        this,
        channelId,
        seq,
        manuallyUnread: manuallyUnread,
      );

  /// [setReadMarker] for many channels in one transaction, so streams over the
  /// channel list wake once rather than once per channel.
  Future<void> setReadMarkers(Iterable<ReadMarker> markers) =>
      cursors_impl.setReadMarkers(this, markers);

  /// Caps every channel's delivered rows to the newest [ceiling], deleting
  /// whatever is older. Body in `message_store_retention.dart`, which also
  /// explains why this is safe to call unconditionally rather than only for
  /// channels a caller knows are closed.
  Future<void> pruneToRetentionCeiling(int ceiling) =>
      retention_impl.pruneToRetentionCeiling(this, ceiling);

  /// The message ids currently held for [channelIds]. See
  /// `message_store_retention.dart` for the reachability reading a caller may
  /// only place on this after [pruneToRetentionCeiling] has already run.
  Future<Set<String>> reachableMessageIds(Iterable<String> channelIds) =>
      retention_impl.reachableMessageIds(this, channelIds);

  /// Moves a channel's cursor forward to the newest of [seqs], as [advance] allows.
  Future<void> advanceCursor(
    String channelId,
    Iterable<int> seqs,
    CursorAdvance advance,
  ) =>
      cursors_impl.advanceCursorHelper(this, channelId, seqs, advance);

  /// Raises a channel's cursor to [seq], the server's head once a catch-up
  /// page is complete: every seq through it is delivered or deleted.
  Future<void> coverCursor(String channelId, int seq) =>
      cursors_impl.coverCursorHelper(this, channelId, seq);

  /// [advanceCursor]'s own shape for `mentionedSeq`, only ever called for a
  /// message whose `mentionsMe` is true.
  Future<void> advanceMentionCursor(String channelId, int seq) =>
      cursors_impl.advanceMentionCursorHelper(this, channelId, seq);

  /// Lowers `mentionedSeq` to the server's [seq] when the row it names is not held.
  Future<void> healMentionCursor(String channelId, int seq) =>
      cursors_impl.healMentionCursorHelper(this, channelId, seq);
}
