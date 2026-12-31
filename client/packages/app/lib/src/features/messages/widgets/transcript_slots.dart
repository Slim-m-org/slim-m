// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The two stand-ins the transcript shows around its rows: the slot above the
/// loaded window and the body of a transcript with no messages.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../sync/providers/shown_sync_status.dart';
import '../../../sync/providers/sync_status.dart';
import '../../../widgets/floating_clearance.dart';
import '../../channels/providers/channel_history.dart';
import '../../channels/providers/history_copy.dart';
import 'history_copy_note.dart';
import 'message_transcript_widgets.dart';

/// The slot at the very top of the loaded window: always present, never
/// absent, so the list's own item count never shifts by one right where the
/// reader is scrolled when a page lands - only what fills it changes.
///
/// Returning null here for a DM once history reached its true start used to
/// be exactly that shift: paging only ever triggers near the far end of the
/// loaded list, so the one item that could vanish always vanished right
/// under the reader's own scroll offset. [ChannelStartHeader] renders
/// generic copy for a DM now instead of nothing, closing the gap without
/// reopening the "Welcome to # a person's name" wording it was never meant
/// to say.
class TranscriptTopSlot extends ConsumerWidget {
  const TranscriptTopSlot({
    super.key,
    required this.channelId,
    required this.history,
    required this.onRetryOlder,
    required this.channelName,
    required this.channelTopic,
    required this.channelIsThread,
    required this.channelIsVoice,
    this.dmAudience = DmAudience.pair,
    required this.threadParent,
    this.holdsFirst = false,
  });

  /// Whether the channel's first message is loaded, so nothing can be earlier.
  final bool holdsFirst;

  final String channelId;
  final ChannelHistory history;
  final VoidCallback onRetryOlder;
  final String? channelName;
  final String? channelTopic;
  final bool channelIsThread;
  final bool channelIsVoice;
  final DmAudience? dmAudience;
  final Widget? threadParent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!history.atStart) {
      // A page asked of a server that was silent may never be answered.
      ref.listen(saysOfflineProvider, (was, now) {
        if (was == true && !now) {
          ref.read(channelHistoryProvider(channelId).notifier).askAgain();
        }
      });
      final offline = ref.watch(saysOfflineProvider);
      if (offline && holdsFirst) return const SizedBox.shrink();
      return HistoryTopAffordance(
        offline: offline,
        failed: history.failed,
        loading: history.loading,
        onRetry: onRetryOlder,
      );
    }
    // Asked only here, where a reader stands at the oldest message there is.
    final mayBeCopied = channelIsThread || channelName != null;
    final isCopying = mayBeCopied
        ? ref.watch(historyIsCopyingProvider(channelId))
        : false;
    if (isCopying ?? false) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [if (channelIsThread) ?threadParent, const HistoryCopyNote()],
      );
    }
    if (channelIsThread) return threadParent ?? const SizedBox.shrink();
    // Not known to start here yet, and nothing to say about it either.
    if (isCopying == null) return const SizedBox.shrink();
    // No name and no audience is a channel not read yet, not a direct message.
    if (channelName == null && dmAudience == null) {
      return const SizedBox.shrink();
    }
    return ChannelStartHeader(
      name: channelName,
      topic: channelTopic,
      isThread: channelIsThread,
      isVoice: channelIsVoice,
      audience: dmAudience ?? DmAudience.pair,
    );
  }
}

/// The transcript body when there are no messages to lay out.
class EmptyTranscript extends StatelessWidget {
  const EmptyTranscript({
    super.key,
    required this.start,
    required this.shrinkWrap,
    required this.syncStatus,
    required this.scrollController,
    required this.channelIsThread,
    required this.threadParent,
  });

  final Widget start;
  final bool shrinkWrap;
  final SyncStatus syncStatus;
  final ScrollController? scrollController;
  final bool channelIsThread;
  final Widget? threadParent;

  @override
  Widget build(BuildContext context) {
    // Reverse-anchored like the populated list, so the welcome sits above the composer, not at the top of an empty pane.
    if (syncStatus == SyncStatus.live) {
      return ListView(
        controller: scrollController,
        reverse: true,
        shrinkWrap: shrinkWrap,
        padding: EdgeInsets.only(
          bottom: AppSpacing.s8 + FloatingClearance.bottomOf(context),
        ),
        children: [
          if (channelIsThread)
            const ChannelStartHeader(name: null, isThread: true),
          start,
        ],
      );
    }
    final waiting = EmptyMessages(syncStatus: syncStatus);
    if (!channelIsThread) return waiting;
    // The parent is known without the sync, so it shows even while the replies cannot.
    return Column(
      children: [
        threadParent ?? const SizedBox.shrink(),
        Expanded(child: waiting),
      ],
    );
  }
}
