// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The conversation: history, live arrivals, search, and the composer.
///
/// This screen holds the state a channel view has to carry across a rebuild
/// (what is being edited, what has been marked read, where the scroll is) and
/// wires the pieces together. The two things it used to also do live next
/// door now: `channel_message_actions.dart` acts on a single message, and
/// `widgets/message_transcript.dart` lays the list out.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../ids.dart';
import '../../../providers/app_lifecycle.dart';
import '../../accounts/providers/account_slot.dart';
import '../../members/providers/blocks_controller.dart';
import '../providers/arrival_readers.dart';
import '../providers/channel_drafts.dart';
import '../providers/dm_departure.dart';
import '../providers/channel_by_id_provider.dart';
import '../widgets/dm_departure_notice.dart';
import '../providers/channel_history.dart';
import '../../messages/providers/message_actions.dart';
import '../../messages/providers/message_context_window.dart';
import '../../messages/providers/message_jump.dart';
import '../../messages/providers/pending_reply.dart';
import '../providers/mounted_channels.dart';
import '../../../providers/providers.dart';
import '../../messages/providers/reply_mention_preference.dart';
import '../../../routing/breakpoints.dart';
import '../../discord_sync/providers/discord_reply.dart';
import '../../members/widgets/blocked_dm_notice.dart';
import '../../messages/widgets/message_transcript_widgets.dart' show DmAudience;
import '../widgets/channel_attachment_drop_zone.dart';
import '../widgets/channel_header.dart';
import '../../composer/providers/command_refused.dart';
import '../../composer/widgets/composer_channel_text.dart';
import '../../composer/widgets/composer_attachments.dart' show StagedSend;
import '../../composer/widgets/composer_text_controller.dart';
import '../../composer/widgets/composer_shortcode_convert.dart'
    show canonicalCustomEmojiText;
import '../../emoji/providers/emoji_catalog_provider.dart'
    show customEmojiIndexProvider;
import 'channel_composer_area.dart';
import 'channel_draft_saver.dart';
import 'channel_read_marker.dart';
import 'channel_screen_streams.dart';
import 'channel_transcript_pane.dart';
import 'channel_transcript_scroll.dart';

export '../../../ids.dart' show newMessageId;

/// One channel's messages.
class ChannelScreen extends ConsumerStatefulWidget {
  const ChannelScreen({
    required this.channelId,
    this.isThread = false,
    this.showHeader = true,
    this.fitContent = false,
    this.autofocusComposer = false,
    super.key,
  });

  final String channelId;

  /// True only from [ThreadScreen], which already knows what it is opening
  /// and does not need to ask the local store. The store's own
  /// `channel?.parentMessageId` is the fallback for the ordinary route
  /// through `ConversationPane`, which never sets this and has always relied
  /// on the row - but a thread reached by URL (a deep link, a reload while
  /// inside one, or `scripts/lib/e2e_threads.py`) has never fetched that row:
  /// a thread is excluded from `GET /channels` and `GET /dms` by design
  /// (docs/decisions/0005-threads.md), so `watchChannelRow` answers null and
  /// this screen built the full parent-channel header, `Pinned messages`,
  /// `Open canvas` and `Toggle member list` included - exactly the chrome
  /// `ThreadScreen`'s own doc comment says must never reach a thread.
  final bool isThread;

  /// False only from `voice_text_pane.dart`, which docks this beside a live
  /// call that already carries its own header
  /// (`_VoiceConversationHeader` in `home_shell.dart`). Left true,
  /// [ChannelHeader] would double up there: a second name/icon row, a second
  /// `CanvasOpenButton` for the same channel, and a "Toggle member list"
  /// button squeezed into a pane narrower than the roster it opens -
  /// [ThreadScreen] withholds this same header for the identical reason.
  /// Search and pins are not reachable from the docked pane as a result;
  /// acceptable for a secondary surface beside a live call, the same trade
  /// [ThreadScreen] already makes for its own docked transcript.
  final bool showHeader;

  /// Sizes to its messages up to the height it is given, for a sheet that
  /// should not open on empty space; a pane fills its height.
  final bool fitContent;

  /// See `ComposerAutofocus`; only the docked thread pane sets it.
  final bool autofocusComposer;

  @override
  ConsumerState<ChannelScreen> createState() => _ChannelScreenState();
}

class _ChannelScreenState extends ConsumerState<ChannelScreen>
    implements ArrivalReader {
  late final _composer = ComposerTextController(
    index: () => ref.read(customEmojiIndexProvider),
  );

  /// The message the next send will reply to, if any. Cleared by sending,
  /// by an explicit cancel, and by switching channels - a reply is scoped to
  /// the conversation it was started in, not carried across a channel switch.
  ReplyDraft? _replyingTo;

  /// Bumped by Reply so the composer takes the caret, as the thread pane's does.
  final _composerFocusRequests = ValueNotifier<int>(0);

  late final ReadMarker _readMarker = ReadMarker(ref);

  /// The scroll controller, the jump-to-latest arrow's visibility, and the
  /// read-marking that follows from both; see `channel_transcript_scroll.dart`.
  late final TranscriptScrollTracker _scrollTracker = TranscriptScrollTracker(
    markRead: _markReadUpToLatest,
  );

  /// Captured once rather than read from `ref` in [dispose]: by then the
  /// element has already detached, and `ref.read` there throws "Cannot use
  /// ref after the widget was disposed" (see `composer.dart`'s own note on
  /// the same trap). The controller itself needs no further `ref` access
  /// once resolved, so holding it plainly is enough.
  late final ChannelDraftsController _drafts = ref.read(channelDraftsProvider);

  /// Writes the composer's text as it is typed; the switch and dispose saves
  /// below stay as the final flush.
  late final ChannelDraftSaver _draftSaver;

  /// Captured once, not read via `ref` in [dispose] - see [_drafts]'s own
  /// note for why. This is the registry `providers/retention_sweep.dart`
  /// reads to know which channels are actually open; see
  /// `providers/mounted_channels.dart`.
  late final MountedChannels _mountedChannels = ref.read(
    mountedChannelsProvider,
  );

  /// Captured once for [dispose], like [_mountedChannels].
  late final ArrivalReaders _arrivalReaders = ref.read(arrivalReadersProvider);
  late final MessageJumpController _jump;

  /// See `channel_screen_streams.dart`: recreates a channel's drift streams
  /// only when the store, channel id, or window actually change, rather than
  /// on every build the way an inline `store.watchChannel(...)` call did.
  final _streams = ChannelStreamCache();

  @override
  void initState() {
    super.initState();
    _mountedChannels.register(widget.channelId);
    _arrivalReaders.add(this);
    _jump = ref.read(messageJumpProvider.notifier);
    // A window opened with no screen to leave must not greet this visit, but a jump under way needs its own; deferred because providers cannot change while the tree builds.
    final channelId = widget.channelId;
    Future.microtask(() {
      final jump = ref.read(messageJumpProvider);
      if (jumpSeekingIn(jump, channelId) ||
          jumpArrivalFor(jump, channelId) != null) {
        return;
      }
      ref.read(messageContextWindowProvider(channelId).notifier).close();
    });
    unawaited(_hydrateExtras());
    // Fresh or reused (see [ReadMarker]), this must open on this channel's own draft.
    _composer.text = _drafts.draftFor(widget.channelId);
    _draftSaver = ChannelDraftSaver(
      composer: _composer,
      drafts: _drafts,
      channelId: () => widget.channelId,
    );
    unawaited(_fillFromRestore());
    _listenForGiveBack();
    Future.microtask(_takePendingReply);
  }

  void Function()? _stopGiveBack;

  void _listenForGiveBack() {
    _stopGiveBack?.call();
    _stopGiveBack = _drafts.listenForGiveBack(
      widget.channelId,
      _takeBack,
      onSent: _dropSent,
      onUserChanged: _onUserChanged,
    );
  }

  void _onUserChanged({required bool typedByThem}) {
    if (!typedByThem) {
      _composer.clear();
      _cancelReply();
    }
    unawaited(_fillFromRestore());
  }

  void _dropSent(String text) {
    if (_composer.text == text) _composer.clear();
  }

  void _takeBack(String text) {
    final current = _composer.text;
    _composer.text = current.trim().isEmpty ? text : '$text\n$current';
  }

  /// A reload opens on this channel before the disk read has finished, so the first draft lookup is empty.
  Future<void> _fillFromRestore() async {
    final channelId = widget.channelId;
    await _drafts.restored;
    if (!mounted || widget.channelId != channelId) return;
    if (_composer.text.isNotEmpty) return;
    _composer.text = _drafts.draftFor(channelId);
  }

  @override
  void didUpdateWidget(ChannelScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    // This State outlives a channel switch (see [ReadMarker]), so the field
    // would otherwise still hold the previous channel's query.
    if (oldWidget.channelId != widget.channelId) {
      _mountedChannels.unregister(oldWidget.channelId);
      _mountedChannels.register(widget.channelId);
      // A jump neither finished nor consumed before the switch must not
      // replay against whichever channel is open next.
      ref.read(messageJumpProvider.notifier).leave(oldWidget.channelId);
      _replyingTo = null;
      Future.microtask(_takePendingReply);
      _scrollTracker.resetForChannelSwitch();
      _drafts.save(oldWidget.channelId, _composer.text);
      _composer.text = _drafts.draftFor(widget.channelId);
      _listenForGiveBack();
      // Re-seed extras: on a route that reuses this State across a switch (a thread modal), initState ran only for the first channel, leaving synced messages' reactions, polls and attachments blank until a live event touched them.
      unawaited(_hydrateExtras());
    }
  }

  /// Through the history controller, which outlives this screen: a channel
  /// closed mid-load must still end with the rows it stored carrying their extras.
  Future<void> _hydrateExtras() =>
      ref.read(channelHistoryProvider(widget.channelId).notifier).hydrate();

  @override
  void dispose() {
    _mountedChannels.unregister(widget.channelId);
    final left = widget.channelId;
    // Deferred, and only for the last screen of the channel: a route change can hold two.
    scheduleMicrotask(() {
      if (!_mountedChannels.isOpen(left)) _jump.leave(left);
    });
    _stopGiveBack?.call();
    _arrivalReaders.remove(this);
    // Last chance to save unsent text before a torn-down State (voice, a DM call, canvas) loses it.
    _drafts.save(widget.channelId, _composer.text);
    _draftSaver.dispose();
    _composer.dispose();
    _composerFocusRequests.dispose();
    _scrollTracker.dispose();
    super.dispose();
  }

  /// Sends, showing the message immediately and reconciling with the server's
  /// copy when it lands. The field is cleared before the first await, so two
  /// calls in one turn cannot both read the same text: the second finds it
  /// empty and returns.
  Future<void> _send(StagedSend attachments) async {
    final go = _takeSend(hasFiles: attachments.ids.isNotEmpty);
    if (go != null) await go(attachments);
  }

  /// Send pressed while files still upload: takes the text now, sends when they are done.
  Future<void> Function(StagedSend) _queueSend() =>
      _takeSend(hasFiles: true, deferred: true)!;

  /// Takes [line] and the reply for a send that goes out later, leaving the field as it is.
  Future<void> Function(StagedSend) _takeLine(String line) =>
      _takeSend(hasFiles: false, line: line)!;

  /// Takes the composed text and reply out of the composer and returns the send itself; null when there is nothing to send.
  Future<void> Function(StagedSend)? _takeSend({
    required bool hasFiles,
    bool deferred = false,
    String? line,
  }) {
    // A line given by the caller (a spoken /tts) is not the field's text, so the field and draft stay.
    final fromField = line == null;
    final text = (line ?? _composer.text).trim();
    // Before the trim, so a picked link's offset still holds.
    final linked = composerWireText(ref, _composer, line: line);
    final sent = canonicalCustomEmojiText(
      linked.trim(),
      ref.read(customEmojiIndexProvider),
    );
    // A staged file is a message on its own, so only a send carrying neither
    // text nor attachment is the one to drop.
    if (text.isEmpty && !hasFiles) return null;
    // The sent row lands in the live window, so a context window would hide it.
    leaveContextWindow(ref, widget.channelId, _scrollTracker);
    if (fromField) {
      _composer.clear();
      _drafts.clear(widget.channelId);
    }
    // Read and cleared before the first await, same as the composer text.
    final channelId = widget.channelId;
    final replying = _replyingTo;
    final sender = ref.read(sessionProvider).tokens?.userId;
    final mentionReply =
        replying?.to.authorId != sender && ref.read(replyMentionProvider);
    final toDiscord = goesToDiscord(ref.read, replying);
    setState(() => _replyingTo = null);

    // The container outlives this screen, which a send can be left behind by.
    final container = ProviderScope.containerOf(context, listen: false);
    final drafts = container.read(channelDraftsProvider);
    final held = fromField && deferred && text.isNotEmpty
        ? drafts.hold(channelId, text)
        : null;
    if (deferred) _scrollToLatest();
    return (attachments) async {
      String? refusal;
      // An upload or a spoken line can outlast the sign-in it was sent under.
      if (container.read(sessionProvider).tokens?.userId != sender) return;
      if (attachments.dropped) {
        if (fromField) drafts.giveBack(channelId, text);
        if (held != null) drafts.releaseHeld(held);
        _restoreReply(channelId, replying);
        return;
      }
      await sendOptimistically(
        container.read,
        id: newMessageId(),
        channelId: channelId,
        authorId: sender ?? '',
        content: sent,
        attachmentIds: attachments.ids,
        spoilerIds: attachments.spoilerIds,
        attachmentInfo: attachments.attachments,
        replyToId: replying?.to.id,
        mentionReply: mentionReply,
        toDiscord: toDiscord,
        onQueued: () {
          if (held != null) drafts.releaseHeld(held);
          // A send that waited for an upload must not move a reader who has since scrolled away.
          final stillHere = mounted && widget.channelId == channelId;
          if (stillHere && (!deferred || _scrollTracker.atLatest)) {
            _scrollToLatest();
          }
        },
        onCommandRefused: (reason) {
          // Whatever was typed meanwhile stays; the command is then a failed row to retry.
          final stillHere = mounted && widget.channelId == channelId;
          if (!stillHere || _composer.text.isNotEmpty) return false;
          _composer.value = TextEditingValue(
            text: text,
            selection: TextSelection.collapsed(offset: text.length),
          );
          refusal = reason;
          return true;
        },
      );
      if (refusal case final reason?) throw CommandRefused(reason);
    };
  }

  /// Puts the reply target of a send that will not happen back, unless the person has moved on.
  void _restoreReply(String channelId, ReplyDraft? replying) {
    if (replying == null || !mounted || widget.channelId != channelId) return;
    if (_replyingTo == null) setState(() => _replyingTo = replying);
  }

  void _startReply(Message message, {bool toDiscord = true}) {
    if (!mounted || message.channelId != widget.channelId) return;
    setState(() => _replyingTo = (to: message, toDiscord: toDiscord));
    _composerFocusRequests.value++;
  }

  void _cancelReply() => setState(() => _replyingTo = null);
  void _chooseDiscord(bool toDiscord) =>
      setState(() => _replyingTo = _replyingTo?.choosing(toDiscord: toDiscord));

  /// A reply started from a search hit, waiting here for this channel to open.
  void _takePendingReply() {
    final pending = ref.read(pendingReplyProvider);
    if (!mounted || pending == null || pending.channelId != widget.channelId) {
      return;
    }
    ref.read(pendingReplyProvider.notifier).state = null;
    _startReply(pending);
  }

  /// The same test `ViewingReporter` applies before telling the server a channel is open.
  bool get _watched =>
      ref.read(appFocusedProvider) && ref.read(accountActiveProvider);

  void _markReadUpToLatest(int seq, int lastReadSeq, bool manuallyUnread) {
    // A search's context window is not the live channel, so its bottom is not the newest message.
    if (!_watched ||
        ref.read(messageContextWindowProvider(widget.channelId)) != null) {
      return;
    }
    _readMarker.advance(
      widget.channelId,
      seq: seq,
      lastReadSeq: lastReadSeq,
      manuallyUnread: manuallyUnread,
    );
  }

  /// The read gate `ChannelTranscriptPane` applies on a rebuild, asked before the message lands.
  @override
  bool readsOnArrival(String channelId) {
    if (!mounted || channelId != widget.channelId || !_watched) return false;
    return ref.read(messageContextWindowProvider(channelId)) == null &&
        _scrollTracker.readsLatest;
  }

  @override
  bool readOnArrival(String channelId, int seq) {
    if (!mounted) return false;
    _readMarker.readOnArrival(channelId, seq);
    return true;
  }

  void _readWhatArrivedUnwatched() {
    if (_watched) _scrollTracker.markReadIfAtLatest();
  }

  void _scrollToLatest() {
    if (!mounted) return;
    _scrollTracker.scrollToLatest(
      duration: AppMotion.reduced(context, AppMotion.slow),
    );
  }

  @override
  Widget build(BuildContext context) {
    final storeAsync = ref.watch(storeProvider);
    final layout = LayoutClass.of(context);
    ref.listen(appFocusedProvider, (_, _) => _readWhatArrivedUnwatched());
    ref.listen(accountActiveProvider, (_, _) => _readWhatArrivedUnwatched());
    ref.listen(pendingReplyProvider, (_, _) => _takePendingReply());
    final blocked = ref.watch(blocksProvider.select((state) => state.ids));

    return storeAsync.when(
      loading: () => const Center(child: AppSpinner(size: AppSpinnerSize.lg)),
      error: (e, _) =>
          const Center(child: Text('Could not open the local store.')),
      data: (store) => StreamBuilder<Channel?>(
        stream: _streams.channelRow(store, widget.channelId),
        builder: (context, channelSnapshot) => _body(
          store: store,
          channel: channelSnapshot.data,
          layout: layout,
          blocked: blocked,
        ),
      ),
    );
  }

  Widget _body({
    required MessageStore store,
    required Channel? channel,
    required LayoutClass layout,
    required Set<String> blocked,
  }) {
    final channelName = channel?.name ?? '';
    final dmPartnerId = channel?.dmParticipantId;
    final blockedDm = dmPartnerId != null && blocked.contains(dmPartnerId);
    final departure = channel != null && channel.kind == 'dm'
        ? ref.watch(dmDepartureProvider(dmPeersOf(channel)))
        : null;
    final topic =
        channel?.about ??
        ref.watch(privateThreadOriginProvider(widget.channelId));
    // Ored with the store's own answer; see isThread's doc comment.
    final isThread = widget.isThread || channel?.parentMessageId != null;
    final isVoice = channel?.kind == 'voice';
    // Only a real named channel (text, voice or canvas) gets its name; shared so the transcript and composer cannot drift.
    final hashChannelName =
        channel?.kind == 'text' ||
            isVoice ||
            (channel?.isCanvasChannel ?? false)
        ? channelName
        : null;
    return ChannelAttachmentDropZone(
      channelId: widget.channelId,
      blockedDm: blockedDm,
      child: Column(
        mainAxisSize: widget.fitContent ? MainAxisSize.min : MainAxisSize.max,
        children: [
          // A thread supplies its own bar at every width; see thread_screen.dart.
          if (layout.showsBothPanes && !isThread && widget.showHeader)
            ChannelHeader(
              channelId: widget.channelId,
              name: channelName,
              topic: departure?.label ?? topic,
              isVoice: isVoice,
              isDm: channel?.kind == 'dm',
              dmParticipantId: dmPartnerId,
              groupMemberIds: channel?.groupMemberIds ?? const [],
              isPersonalSpace: channel?.isPersonalSpace ?? false,
              restricted: channel?.restricted ?? false,
            ),
          ChannelTranscriptPane(
            channelId: widget.channelId,
            store: store,
            streams: _streams,
            scrollTracker: _scrollTracker,
            composer: _composer,
            hashChannelName: hashChannelName,
            isVoice: isVoice,
            // No row yet says nothing about who a conversation is between.
            dmAudience: channel == null
                ? null
                : channel.isPersonalSpace
                ? DmAudience.self
                : channel.isGroupDm
                ? DmAudience.group
                : DmAudience.pair,
            channelTopic: topic,
            isThread: isThread,
            lastReadSeq: channel?.lastReadSeq ?? 0,
            syncedSeq: channel?.cursor ?? 0,
            manuallyUnread: channel?.manuallyUnread ?? false,
            onMarkRead: _markReadUpToLatest,
            onReply: _startReply,
            fitContent: widget.fitContent,
          ),
          if (departure != null && !blockedDm)
            DmDepartureNotice(departure: departure),
          blockedDm
              ? BlockedDmNotice(userId: dmPartnerId, name: channelName)
              : ChannelComposerArea(
                  channelId: widget.channelId,
                  controller: _composer,
                  channelName: hashChannelName ?? '',
                  onSend: _send,
                  onQueueSend: _queueSend,
                  onTakeLine: _takeLine,
                  replyingTo: _replyingTo,
                  onCancelReply: _cancelReply,
                  onReplyToDiscord: _chooseDiscord,
                  autofocus: widget.autofocusComposer,
                  focusRequests: _composerFocusRequests,
                  reportsExtent: !isThread,
                ),
        ],
      ),
    );
  }
}
