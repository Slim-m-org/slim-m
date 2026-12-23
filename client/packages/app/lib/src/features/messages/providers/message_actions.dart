// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Message-row actions shared by any screen that renders a message: reaction
/// and poll-vote toggles apply an optimistic local update before the real
/// request, reverting on failure; edit and delete let the request fail up to
/// the caller, which has a user-visible error to show. The `can*` gates decide what a caller may even offer,
/// mirroring the server's own author-or-permission checks.
///
/// A send (and its retry) is the third shape: it applies its optimistic row
/// immediately and marks it failed on refusal, with nothing thrown up to a
/// caller at all - that is what lets `SyncController` retry a failed send on
/// reconnect with nobody to report a failure to.
library;

import 'package:flutter/foundation.dart' show VoidCallback;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart';

import '../../app_commands/providers/app_command_runs.dart';
import '../../../api_failure.dart';
import '../../../permissions.dart';
import 'channel_send_queue.dart';
import 'failed_send_resender.dart';
import 'message_extras.dart';
import 'message_notes.dart';
import 'poll_vote_failure.dart';
import 'message_search.dart' show ProviderReader;
import '../../../providers/providers.dart';
import '../../channels/providers/slow_mode_controller.dart';

export 'reaction_actions.dart' show hasReacted, setReaction;

const _sendAction = 'send the message';
const _commandAction = 'run the command';

/// Casts (or changes) a vote, applied optimistically like a reaction, so the
/// poll responds before the `poll.voted` frame confirms it.
///
/// A refusal takes the vote back off the screen and is left in
/// [pollVoteFailureProvider], where the poll shows it with a way to retry.
Future<void> castVote(WidgetRef ref, String messageId, int option) =>
    _vote(ref, messageId, PollBallot(option: option), 'cast your vote');

/// Casts (or replaces) a ranked ballot, best first, the same way as [castVote].
Future<void> castRanking(WidgetRef ref, String messageId, List<int> ranking) =>
    _vote(ref, messageId, PollBallot(ranking: ranking), 'cast your ranking');

Future<void> _vote(
  WidgetRef ref,
  String messageId,
  PollBallot ballot,
  String whatFailed,
) async {
  final inFlight = ref.read(pollVotesInFlightProvider);
  // A second vote would snapshot the first one's optimistic poll as its way back, so the newest waits its turn.
  if (inFlight.containsKey(messageId)) {
    inFlight[messageId] = (ballot: ballot, whatFailed: whatFailed);
    return;
  }
  final send = _VoteSender(
    extras: ref.read(messageExtrasProvider.notifier),
    failures: ref.read(pollVoteFailuresProvider.notifier),
    client: ref.read(apiProvider),
    messageId: messageId,
  );
  QueuedPollBallot? next = (ballot: ballot, whatFailed: whatFailed);
  try {
    while (next != null) {
      inFlight[messageId] = null;
      await send(next);
      next = inFlight[messageId];
    }
  } finally {
    inFlight.remove(messageId);
  }
}

class _VoteSender {
  _VoteSender({
    required this.extras,
    required this.failures,
    required this.client,
    required this.messageId,
  });

  final MessageExtrasController extras;
  final MessageNotes<PollVoteFailure> failures;
  final api.SlimmApi client;
  final String messageId;

  Future<void> call(QueuedPollBallot vote) async {
    final ballot = vote.ballot;
    final ranking = ballot.ranking;
    final before = extras.extrasFor(messageId).poll;
    failures.put(messageId, null);
    extras.applyLocalVote(
      messageId,
      ranking?.first ?? ballot.option!,
      ranking: ranking,
    );
    final applied = extras.extrasFor(messageId).poll;
    try {
      await client.votePoll(
        messageId: messageId,
        option: ballot.option,
        ranking: ranking,
      );
    } on api.ApiException catch (error, stack) {
      if (before != null && applied != null) {
        extras.revertLocalVote(messageId, before: before, applied: applied);
      }
      failures.put(
        messageId,
        PollVoteFailure(
          reportFailureSentence(api.LogTag.ui, vote.whatFailed, error, stack),
          ballot,
        ),
      );
    }
  }
}

bool _isAuthor(Message message, String? myUserId) =>
    message.authorId != null && message.authorId == myUserId;

/// Any live message, own included - unlike edit and delete, replying to your
/// own message is completely ordinary. Gated on SEND_MESSAGES, the same bit
/// the server checks on the send this starts: offering it to somebody a
/// timeout or an overwrite has denied would only ever end in the 400 that
/// permission produces.
bool canReplyToMessage(Message message, int myPermissions) =>
    !message.pending &&
    !message.failed &&
    myPermissions.hasPermission(Perm.sendMessages);

/// Gated the same way [canReplyToMessage] is - opening a thread is a way of
/// sending, not a way of managing the channel - plus one more: never inside
/// a thread already. Nesting is refused server-side (see
/// `docs/decisions/0005-threads.md`), so this keeps the menu from offering
/// an action that would only ever come back a 400.
bool canOpenThreadFor(
  Message message,
  int myPermissions, {
  required bool channelIsThread,
}) => !channelIsThread && canReplyToMessage(message, myPermissions);

/// Own message only, matching the server: nobody edits another's message,
/// moderators and administrators included, and a poll, app launch or call
/// record (its [extras]) is never edited.
bool canEditMessage(
  Message message,
  String? myUserId, [
  MessageExtras? extras,
]) =>
    !message.pending &&
    !message.failed &&
    _isAuthor(message, myUserId) &&
    !(extras?.isCard ?? false);

/// The caller's own most recent editable message in [messages] (oldest
/// first, [MessageStore.watchChannel]'s own order), or null if there isn't
/// one. Backs "Up in an empty composer edits your last message": scanning
/// from the end finds the newest match without sorting by `seq` again.
Message? lastEditableOwnMessage(
  List<Message> messages,
  String? myUserId, [
  Map<String, MessageExtras> extras = const {},
]) {
  for (final message in messages.reversed) {
    if (canEditMessage(message, myUserId, extras[message.id])) return message;
  }
  return null;
}

/// The caller's own most recent editable message in [channelId], or null -
/// what Up in an empty composer opens for editing. Takes [store] and
/// [myUserId] already resolved rather than a [WidgetRef], so the one await
/// in here is the only one: a caller that reads providers before and after
/// can put its own `mounted` check around them instead of this function
/// guessing whether its `ref` is still good partway through.
Future<Message?> lastOwnMessageInChannel(
  MessageStore store,
  String channelId,
  String? myUserId, [
  Map<String, MessageExtras> extras = const {},
]) async {
  final messages = await store.channelSnapshot(channelId);
  return lastEditableOwnMessage(messages, myUserId, extras);
}

/// Own message, or MANAGE_MESSAGES. A pending or failed send was never
/// stored server-side, so it has nothing here to delete; its own
/// retry/discard row covers that case instead.
bool canDeleteMessage(Message message, String? myUserId, int myPermissions) =>
    !message.pending &&
    !message.failed &&
    (_isAuthor(message, myUserId) ||
        myPermissions.hasPermission(Perm.manageMessages));

/// MANAGE_MESSAGES only; there is no author exception for pinning.
bool canManageMessagePin(Message message, int myPermissions) =>
    !message.pending &&
    !message.failed &&
    myPermissions.hasPermission(Perm.manageMessages);

/// Own message, or MANAGE_MESSAGES, like [canDeleteMessage]; the server
/// applies the same rule to the removal.
bool canRemoveLinkPreviews(
  Message message,
  String? myUserId,
  int myPermissions,
) => canDeleteMessage(message, myUserId, myPermissions);

/// Why the last removal of a message's link previews was refused, by message.
final linkPreviewRemovalErrorsProvider =
    NotifierProvider<MessageNotes<String>, Map<String, String>>(
      MessageNotes.new,
    );

/// One message's refusal, for the list to show; null when nothing was refused.
final linkPreviewRemovalErrorProvider = Provider.autoDispose
    .family<String?, String>(
      (ref, messageId) => ref.watch(
        linkPreviewRemovalErrorsProvider.select((all) => all[messageId]),
      ),
    );

/// Hides [message]'s link-preview cards for everyone. Applied locally first;
/// a refusal puts them back and leaves the reason in [linkPreviewRemovalErrorProvider].
Future<void> removeLinkPreviews(WidgetRef ref, Message message) async {
  // The hide below unmounts the caller, so everything the end needs is read before it.
  final extras = ref.read(messageExtrasProvider.notifier);
  final errors = ref.read(linkPreviewRemovalErrorsProvider.notifier);
  final request = ref
      .read(apiProvider)
      .removeMessageLinkPreviews(
        channelId: message.channelId,
        messageId: message.id,
      );
  errors.put(message.id, null);
  extras.beginLocalLinkPreviewsRemoval(message.id);
  try {
    await request;
    extras.confirmLocalLinkPreviewsRemoval(message.id);
  } on api.ApiException catch (e, stack) {
    final sentence = reportFailureSentence(
      api.LogTag.ui,
      'remove the link previews',
      e,
      stack,
    );
    if (extras.rollBackLocalLinkPreviewsRemoval(message.id)) {
      errors.put(message.id, sentence);
    }
  }
}

/// MANAGE_MESSAGES only, matching bulk-delete's own server-side gate with no
/// author exception - unlike [canDeleteMessage], which a plain member also
/// satisfies for their own message. That gap matters here specifically:
/// selection mode lets any visible message be added once it starts, so
/// keying the entry point off [canDeleteMessage] would let a plain member
/// open the mode from their own message and then pick someone else's.
bool canStartSelectingMessages(Message message, int myPermissions) =>
    canManageMessagePin(message, myPermissions);

/// Any live message not your own. The server enforces no authorship rule
/// on `/reports`; this is purely a client-side UX gate.
bool canReportMessage(Message message, String? myUserId) =>
    !message.pending && !message.failed && !_isAuthor(message, myUserId);

/// Any live message, own included: forwarding reads [Message.content], it
/// never re-sends the exact stored row, and the destination picker only
/// ever offers a channel or DM the caller can already send to - so unlike
/// [canReplyToMessage] this needs no permission check against the *current*
/// channel at all.
bool canForwardMessage(Message message) => !message.pending && !message.failed;

/// Linking needs a message the server already has, for the same reason
/// forwarding and saving do: the id is the client's, but nothing else can reach
/// the row it names until the send is acknowledged, so a link to a pending
/// message would resolve to nothing for whoever followed it.
///
/// No permission check. A link is a string; following one runs the same
/// authorization the recipient's own channel read already does, and a link to a
/// channel they cannot see simply fails to find the message.
bool canCopyMessageLink(Message message) => !message.pending && !message.failed;

/// Saving needs a message the server already has, for the same reason
/// forwarding does: the id is the client's, but the row it names is not
/// there until the send is acknowledged. No permission beyond being able
/// to read it - keeping something you can see is not a further privilege.
bool canSaveMessage(Message message) => !message.pending && !message.failed;

/// Blocking is keyed by author id, so a message with no live author (its
/// account was deleted and the content anonymized) has nobody left to block.
bool canBlockMessageAuthor(Message message, String? myUserId) =>
    !message.pending &&
    !message.failed &&
    message.authorId != null &&
    !_isAuthor(message, myUserId);

/// Edits a message, then applies the server's returned copy (with its
/// fresh `edited_at`) to the local store and the extras cache the same way
/// a live `message.edited` event would, so the row's own edited marker
/// updates without waiting for that broadcast to loop back.
///
/// Takes a [ProviderReader] from a container, not a `WidgetRef`: the pane that
/// started the edit can be gone before the request answers.
Future<void> editMessageAction(
  ProviderReader read,
  Message message,
  String content,
) async {
  final updated = await read(apiProvider).editMessage(
    channelId: message.channelId,
    messageId: message.id,
    content: content,
  );
  final store = await read(storeProvider.future);
  await store.applyMessage(updated);
  read(messageExtrasProvider.notifier).applyMessage(updated);
}

/// Deletes a message server-side, then drops its local row so it vanishes
/// from this device immediately rather than waiting for the `message.deleted`
/// broadcast [SyncController] applies the same way.
///
/// Takes a [ProviderReader] for the reason [editMessageAction] does.
Future<void> deleteMessageAction(ProviderReader read, Message message) async {
  await read(
    apiProvider,
  ).deleteMessage(channelId: message.channelId, messageId: message.id);
  final store = await read(storeProvider.future);
  await store.discard(message.id);
}

/// Deletes several messages in one request, then drops their local rows the
/// same way [deleteMessageAction] drops one.
///
/// One request rather than a loop, which is the whole point of the endpoint:
/// a loop would hold the moderator through N round trips while a raid
/// continues, and would half-succeed in a way neither they nor the audit log
/// could describe afterwards.
///
/// Ids the server did not delete - already gone, or never in this channel -
/// are not an error there, so nothing is reported here either. The local
/// discard is unconditional for the same reason: a row for a message the
/// server says is not there should not survive on this device.
Future<void> bulkDeleteMessagesAction(
  ProviderReader read, {
  required String channelId,
  required List<String> messageIds,
}) async {
  if (messageIds.isEmpty) return;
  await read(
    apiProvider,
  ).bulkDeleteMessages(channelId: channelId, messageIds: messageIds);
  final store = await read(storeProvider.future);
  for (final id in messageIds) {
    await store.discard(id);
  }
}

/// Puts a message on screen before the network has answered, then reconciles
/// with the server's copy.
///
/// The id is the caller's and is reused on retry, so a retry after an
/// uncertain failure can never post twice - the server's own send route is
/// idempotent by (channel, author, id), and this is the one place that
/// invariant is spent. Takes a [ProviderReader] rather than either ref type
/// directly (see that typedef's own doc comment): a screen's manual retry
/// holds a `WidgetRef`, and `SyncController`'s reconnect retry holds a plain
/// `Ref`, and the two share no common supertype in this Riverpod version.
///
/// [onQueued] fires once the local row exists and before the request goes
/// out, which is when a sender wants the transcript scrolled. The request
/// waits for every send in [channelId] called before this one, see [ChannelSendQueue].
///
/// [onCommandRefused] is offered the text of a command that cannot run; the row goes away
/// when it answers true, and is a failed send like any other when not.
Future<void> sendOptimistically(
  ProviderReader read, {
  required String id,
  required String channelId,
  required String authorId,
  required String content,
  List<String> attachmentIds = const [],
  List<String> spoilerIds = const [],
  List<api.Attachment> attachmentInfo = const [],
  String? replyToId,
  bool mentionReply = true,
  VoidCallback? onQueued,
  bool Function(String reason)? onCommandRefused,
}) async {
  // Before the first await, so a local write that has to retry cannot let a later send overtake this one.
  final slot = read(channelSendQueueProvider).reserve(channelId);
  final sender = read(sessionProvider).tokens?.userId;
  bool stillSender() => read(sessionProvider).tokens?.userId == sender;
  try {
    final store = await read(storeProvider.future);
    if (!stillSender()) return;
    final me = read(effectiveMeProvider);
    await _keepLocally(
      'queue the message',
      stillSender,
      () => store.addPending(
        id: id,
        channelId: channelId,
        authorId: authorId,
        authorDisplayName: me?.id == authorId ? me?.displayName : null,
        content: content,
        replyToId: replyToId,
        mentionReply: mentionReply,
        attachmentIds: attachmentIds,
        spoilerIds: spoilerIds,
        attachmentInfo: attachmentInfo,
      ),
    );
    onQueued?.call();
    try {
      final client = read(apiProvider);
      final sent = await slot.run(
        () async => stillSender()
            ? await client.sendMessage(
                channelId: channelId,
                id: id,
                content: content,
                attachmentIds: attachmentIds,
                spoilerAttachmentIds: spoilerIds,
                replyToId: replyToId,
                mentionReply: mentionReply,
              )
            : null,
      );
      if (sent == null || !stillSender()) return;
      // Lands on the same row, because it carries the same id.
      await _keepLocally(
        'store the sent message',
        stillSender,
        () => sent.deleted ? store.discard(id) : store.applyMessage(sent),
      );
      if (sent.deleted) {
        read(usedCommandNamesProvider.notifier).rememberTyped(id, content);
      } else {
        read(messageExtrasProvider.notifier).applyMessage(sent);
      }
      // The device clock, since the countdown ticks on it; the server's `created_at` can sit minutes off a skewed device and pin the countdown.
      read(
        slowModeLastSentProvider.notifier,
      ).recordSent(channelId, DateTime.now());
    } on api.ApiException catch (e, stack) {
      api.reportFailure(api.LogTag.ui, _sendAction, e, stack);
      if (stillSender()) {
        if (api.isCommandRefusal(e) &&
            (onCommandRefused?.call(describeApiFailure(_commandAction, e)) ??
                false)) {
          await store.discardUnsent(id);
          return;
        }
        await store.markFailed(id, reason: _sendFailureReason(e));
        if (e is api.TransportException) {
          read(failedSendResenderProvider).request();
        }
      }
    } on Object catch (e, stack) {
      api.reportFailure(api.LogTag.ui, _sendAction, e, stack);
      if (stillSender()) {
        await store.markFailed(
          id,
          reason: 'Could not send the message. Retry it.',
        );
      }
    }
  } finally {
    slot.release();
  }
}

/// The reason stored on a send that failed for lack of a connection; the automatic resender matches it.
const unreachableSendReason =
    'Could not reach the server. Retry, or it is sent again when you reconnect.';

/// `retryFailedSends` resends on the next reconnect, so this must not read as final; a proxy page or one
/// dropped request leaves the socket up with no reconnect coming, so it points to Retry too.
String _sendFailureReason(api.ApiException e) => e is api.TransportException
    ? unreachableSendReason
    : describeApiFailure(_sendAction, e);

/// Retries a local write that lost a lock race, then logs and goes on: the
/// server copy is what counts, and sync fills the row in when the write
/// never lands.
Future<void> _keepLocally(
  String what,
  bool Function() stillWanted,
  Future<void> Function() write,
) async {
  const attempts = 3;
  for (var attempt = 1; stillWanted(); attempt++) {
    try {
      return await write();
    } on Object catch (error, stack) {
      if (attempt < attempts) {
        await Future<void>.delayed(Duration(milliseconds: 250 * attempt));
        continue;
      }
      api.AppLog.error(
        api.LogTag.data,
        'Could not $what locally',
        error: error,
        stack: stack,
      );
      return;
    }
  }
}

/// Re-sends a message whose first attempt failed, under its original id.
/// Called both from a message row's own manual retry button and from
/// `SyncController`'s automatic retry on reconnect.
Future<void> retryMessage(ProviderReader read, Message message) async {
  final store = await read(storeProvider.future);
  await sendOptimistically(
    read,
    id: message.id,
    channelId: message.channelId,
    authorId: message.authorId ?? '',
    content: message.content,
    attachmentIds: await store.pendingAttachmentIds(message.id),
    spoilerIds: await store.pendingSpoilerIds(message.id),
    attachmentInfo: await store.pendingAttachmentInfo(message.id),
    replyToId: message.replyToId,
    mentionReply: await store.pendingMentionReply(message.id),
  );
}

/// Discards a failed send. Nothing reached the server, so nothing to undo.
Future<void> discardMessage(ProviderReader read, Message message) async =>
    (await read(storeProvider.future)).discardUnsent(message.id);
