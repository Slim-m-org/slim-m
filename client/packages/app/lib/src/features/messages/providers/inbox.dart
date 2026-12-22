// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What is waiting for the reader across the Space: channels with an unread
/// mention first, then the rest that are unread, built from the local store.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_data/data.dart';

import '../../../providers/providers.dart';
import '../../channels/providers/channel_notification_overrides_controller.dart';
import '../../members/providers/blocks_controller.dart';
import 'repost_blocks.dart';
import 'unread_indicator_rules.dart';

/// One channel with something waiting. [message] is the mention when
/// [mentioned], else the channel's newest message; null when not held locally.
class InboxEntry {
  const InboxEntry({
    required this.channel,
    required this.mentioned,
    required this.unread,
    this.message,
  });

  final Channel channel;
  final bool mentioned;
  final int unread;
  final Message? message;
}

/// Entries shown at most, so a long absence cannot build a thousand rows.
const inboxLimit = 100;

typedef _Waiting = ({Channel channel, bool mentioned});

/// Channels the rail would light, with whether a mention is waiting.
List<_Waiting> _waiting(
  Iterable<Channel> channels,
  ChannelNotificationOverridesState overrides,
) {
  final waiting = <_Waiting>[];
  for (final channel in channels) {
    final indicator = unreadIndicatorForChannel(
      channel,
      channelOverride: overrides.effectiveFor(channel),
      isDm: channel.dmParticipantId != null || channel.isGroupDm,
    );
    if (!indicator.unread && !indicator.mentioned) continue;
    waiting.add((channel: channel, mentioned: indicator.mentioned));
  }
  return waiting;
}

/// Every channel the inbox would list, uncut by [inboxLimit], for "Mark all read".
List<String> unreadChannelIds(
  Iterable<Channel> channels,
  ChannelNotificationOverridesState overrides,
) => [for (final w in _waiting(channels, overrides)) w.channel.id];

/// A blocked member's message is no preview; the row keeps its unread count.
Message? _unlessBlocked(
  Message? message,
  Set<String> blocked,
  Set<String> hiddenReposts,
) => message == null || hiddenByBlock(message, blocked, hiddenReposts)
    ? null
    : message;

/// Channels the rail would light, in the order the inbox lists them.
Future<List<InboxEntry>> buildInbox(
  MessageStore store,
  Iterable<Channel> channels,
  ChannelNotificationOverridesState overrides, {
  Set<String> blocked = const {},
  Set<String> hiddenReposts = const {},
}) async {
  final waiting = _waiting(channels, overrides);
  final messages = await store.inboxMessages({
    for (final w in waiting)
      w.channel.id: w.mentioned ? w.channel.mentionedSeq : null,
  });
  final entries = [
    for (final w in waiting)
      InboxEntry(
        channel: w.channel,
        mentioned: w.mentioned,
        unread: w.channel.standingSeq - w.channel.lastReadSeq,
        message: _unlessBlocked(messages[w.channel.id], blocked, hiddenReposts),
      ),
  ];
  entries.sort((a, b) {
    if (a.mentioned != b.mentioned) return a.mentioned ? -1 : 1;
    return (b.message?.createdAt ?? 0).compareTo(a.message?.createdAt ?? 0);
  });
  return entries.take(inboxLimit).toList(growable: false);
}

final inboxProvider = StreamProvider.autoDispose<List<InboxEntry>>((
  ref,
) async* {
  final store = await ref.watch(storeProvider.future);
  final overrides = ref.watch(channelNotificationOverridesProvider);
  final blocked = ref.watch(blocksProvider.select((s) => s.ids));
  final reposts = ref.watch(blockedRepostIdsProvider).ids;
  yield* store.watchChannels().asyncMap((channels) async {
    final entries = await buildInbox(
      store,
      channels,
      overrides,
      blocked: blocked,
      hiddenReposts: reposts,
    );
    return entries;
  });
});

/// Ids of every unread channel, read at the moment "Mark all read" is pressed.
final inboxUnreadIdsProvider = FutureProvider.autoDispose<List<String>>((
  ref,
) async {
  final store = await ref.watch(storeProvider.future);
  final overrides = ref.watch(channelNotificationOverridesProvider);
  final channels = await store.allChannels();
  return unreadChannelIds(channels, overrides);
});
