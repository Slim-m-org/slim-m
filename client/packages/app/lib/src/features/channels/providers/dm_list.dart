// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which direct messages the rail lists, in what order, and how many this
/// device asked for. Newest activity first everywhere, as `GET /dms` sorts them.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:clock/clock.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart';

import '../../../providers/preference_controller.dart';
import '../../../providers/app_lifecycle.dart';
import '../../../providers/providers.dart';
import '../../messages/providers/unread_indicator_rules.dart';
import '../../voice/providers/dm_call_activity.dart';
import 'channel_drafts.dart';
import 'channel_notification_overrides_controller.dart';
import 'dms.dart';

/// Rows the rail aims for unless this device chose another number.
const railDmRows = 5;

/// The largest number that can be chosen; one past it is "All".
const railDmRowsMax = 50;
const railDmRowsAll = railDmRowsMax + 1;

/// The most rows unread conversations can push it to, unless more were chosen.
const railDmUnreadCap = 12;

const railDmRowsKey = 'slimm.appearance.dm_rail_rows';

class RailDmRowsController extends IntPreferenceController {
  RailDmRowsController(super.ref)
    : super(
        storageKey: railDmRowsKey,
        fallback: railDmRows,
        normalise: (v) => v.clamp(1, railDmRowsAll),
      );
}

final railDmRowsControllerProvider =
    StateNotifierProvider<RailDmRowsController, int>(RailDmRowsController.new);

/// Every direct message's last activity, by channel id. Not autoDispose: the
/// rail is rebuilt with its drawer and would flash unsorted each time.
final dmActivityProvider = StreamProvider<Map<String, int>>((ref) {
  // Watched rather than awaited, see channelByIdProvider.
  final store = ref.watch(storeProvider).valueOrNull;
  if (store == null) return const Stream.empty();
  return store.watchDmActivity();
});

/// Every conversation but Notes, for a screen that has no rail's list to read.
final dmChannelsProvider = StreamProvider.autoDispose<List<Channel>>((ref) {
  final store = ref.watch(storeProvider).valueOrNull;
  if (store == null) return const Stream.empty();
  return store.watchRailChannels().map(
    (channels) => [
      for (final c in channels)
        if (c.kind == dmChannelKind && !c.isPersonalSpace) c,
    ],
  );
});

/// Every direct message's newest message and unread count, by channel id.
final dmPreviewsProvider = StreamProvider.autoDispose<Map<String, DmPreview>>((
  ref,
) {
  final store = ref.watch(storeProvider).valueOrNull;
  if (store == null) return const Stream.empty();
  return store.watchDmPreviews();
});

/// Today's date, changing at midnight so a list left open does not call yesterday
/// today, and on resume, since a sleeping phone runs no timer.
final dmListTodayProvider = Provider.autoDispose<DateTime>((ref) {
  final now = clock.now();
  final midnight = DateTime(now.year, now.month, now.day + 1);
  final turn = Timer(
    midnight.difference(now) + const Duration(seconds: 1),
    ref.invalidateSelf,
  );
  ref.onDispose(turn.cancel);
  ref.listen(appLifecycleProvider, (_, next) {
    if (next == AppLifecycleState.resumed) ref.invalidateSelf();
  });
  return DateTime(now.year, now.month, now.day);
});

/// [channels] newest activity first; a tie keeps the given order.
List<Channel> sortDmsByActivity(
  List<Channel> channels,
  Map<String, int> activity,
) {
  int at(Channel c) => activity[c.id] ?? c.createdAt;
  final indexed = channels.indexed.toList()
    ..sort((a, b) {
      final byActivity = at(b.$2).compareTo(at(a.$2));
      return byActivity != 0 ? byActivity : a.$1.compareTo(b.$1);
    });
  return [for (final (_, channel) in indexed) channel];
}

/// The conversations whose row draws as unread, so a muted one counts only
/// when it was marked unread by hand.
Set<String> unreadDmIds(
  List<Channel> channels,
  api.NotificationPreference? Function(String channelId) overrideFor,
) => {
  for (final channel in channels)
    if (unreadIndicatorForChannel(
      channel,
      channelOverride: overrideFor(channel.id),
      isDm: true,
    ).unread)
      channel.id,
};

/// The rail's rows out of [sorted]: the newest [rows], on top of them every
/// [pinned] one, then the newest unread up to [railDmUnreadCap] rows in all.
Set<String> selectRailDms(
  List<String> sorted, {
  required Set<String> unread,
  required Set<String> pinned,
  int rows = railDmRows,
}) {
  if (rows >= railDmRowsAll || sorted.length <= rows) return sorted.toSet();
  final chosen = {...sorted.take(rows), ...sorted.where(pinned.contains)};
  final room = math.max(0, math.max(railDmUnreadCap, rows) - chosen.length);
  final waiting = sorted.where(
    (id) => unread.contains(id) && !chosen.contains(id),
  );
  return {...chosen, ...waiting.take(room)};
}

/// [previous]'s order, held while somebody points at it: what is gone leaves,
/// and only [additions] join, at the end, so nothing moves under them.
List<String> heldOrder(
  List<String> previous, {
  required Set<String> exists,
  required Iterable<String> additions,
}) {
  final held = [
    for (final id in previous)
      if (exists.contains(id)) id,
  ];
  final have = held.toSet();
  return [...held, ...additions.where((id) => !have.contains(id))];
}

/// The rail's direct messages as they would be drawn now, for keyboard cycling.
List<Channel> railDmsNow(
  ProviderContainer container,
  List<Channel> channels, {
  String? openId,
}) {
  final dms = [
    for (final c in channels)
      if (c.kind == dmChannelKind && !c.isPersonalSpace) c,
  ];
  final sorted = sortDmsByActivity(
    dms,
    container.read(dmActivityProvider).valueOrNull ?? const {},
  );
  final overrides = container.read(channelNotificationOverridesProvider);
  final calls = container.read(dmCallActivityProvider);
  final shown = selectRailDms(
    [for (final c in sorted) c.id],
    rows: container.read(railDmRowsControllerProvider),
    unread: unreadDmIds(sorted, overrides.overrideFor),
    pinned: {
      ?openId,
      ...container.read(draftedChannelIdsProvider),
      for (final entry in calls.entries)
        if (entry.value) entry.key,
    },
  );
  return [
    for (final c in sorted)
      if (shown.contains(c.id)) c,
  ];
}
