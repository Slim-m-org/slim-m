// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Keeps a per-channel bot list honest: which bots are online, and which may
/// be in the channel at all.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/live_events.dart';
import '../../../providers/providers.dart';
import '../../../providers/sync_controller.dart';
import 'settling_timer.dart';
import 'user_profiles.dart';

/// How long a burst of access changes settles before the bots are asked for again.
const botAccessRefetchDelay = Duration(milliseconds: 400);

/// The longest a burst that never settles may hold that back.
const botAccessRefetchLimit = Duration(seconds: 2);

/// Refetches the provider for [channelId] when a bot in its result changes
/// presence, when one did so while the fetch was in flight, when the socket
/// comes back after a gap, and after anything that can move what a bot or the
/// viewer may see there. Call [BotPresenceWatch.loaded] with the bot ids once
/// fetched.
///
/// A bot shut out of the channel is not in the result, so a change to some
/// member cannot be matched against the bots listed: the member's profile says
/// whether they are a bot, and a person's joins and roles ask for nothing.
BotPresenceWatch watchBotPresence(
  Ref ref,
  String channelId, {
  bool Function(api.ServerEvent event)? alsoWhen,
}) {
  final watch = BotPresenceWatch._();
  final me = ref.read(sessionProvider).tokens?.userId;
  final profiles = ref.read(batchProfilesControllerProvider.notifier);
  final refetch = SettlingTimer(
    ref.invalidateSelf,
    delay: botAccessRefetchDelay,
    limit: botAccessRefetchLimit,
  );

  void onMoved(api.ServerEvent event) {
    final member = _memberMoved(event);
    if (member == null) return;
    if (member == me || watch._bots.contains(member)) {
      refetch.schedule();
    } else if (event is! api.MemberRemoved) {
      // A removal can only take away, and a bot it takes away is listed.
      unawaited(_scheduleIfBot(profiles, member, refetch));
    }
  }

  final changes = ref.read(liveEventsProvider).listen((event) {
    if (alsoWhen != null && alsoWhen(event)) ref.invalidateSelf();
    if (event is api.PresenceChanged) watch._onPresence(event.userId, ref);
    if (_movesAccess(event, channelId, me)) refetch.schedule();
    onMoved(event);
  });
  ref.onDispose(() {
    refetch.dispose();
    unawaited(changes.cancel());
  });
  ref.listen(syncControllerProvider, (previous, next) {
    if (next == SyncStatus.live && previous != SyncStatus.live) {
      ref.invalidateSelf();
    }
  });
  return watch;
}

Future<void> _scheduleIfBot(
  BatchProfilesController profiles,
  String userId,
  SettlingTimer refetch,
) async {
  try {
    final profile = await profiles.profile(userId);
    if (profile?.isBot ?? false) refetch.schedule();
  } catch (error, stack) {
    api.AppLog.swallowed(
      api.LogTag.sync,
      'Whether a moved member is a bot',
      error,
      stack,
    );
    // Unknown is treated as a bot: a needless fetch beats a list that stays wrong.
    refetch.schedule();
  }
}

bool _movesAccess(api.ServerEvent event, String channelId, String? me) =>
    switch (event) {
      api.OverwriteChanged(channelId: final changed) => changed == channelId,
      // A move to another category arrives as an update of the channel.
      api.ChannelUpdated(:final channel) => channel.id == channelId,
      api.CategoryChanged() || api.RoleChanged() || api.OwnerChanged() => true,
      api.JoinGateChanged(:final userId) => userId == null || userId == me,
      _ => false,
    };

/// The member whose own standing [event] changes.
String? _memberMoved(api.ServerEvent event) => switch (event) {
  api.MemberRoleChanged(:final userId) ||
  api.MemberJoined(:final userId) ||
  api.MemberRestored(:final userId) ||
  api.MemberRemoved(:final userId) ||
  api.MemberTimeoutChanged(:final userId) => userId,
  _ => null,
};

class BotPresenceWatch {
  BotPresenceWatch._();

  final _bots = <String>{};
  final _seenWhileLoading = <String>{};
  bool _isLoaded = false;

  void _onPresence(String userId, Ref ref) {
    if (!_isLoaded) {
      _seenWhileLoading.add(userId);
    } else if (_bots.contains(userId)) {
      ref.invalidateSelf();
    }
  }

  /// Records the bots in the fetched result; a presence change that landed
  /// before this for one of them means the result may already be stale.
  void loaded(Ref ref, Iterable<String> botIds) {
    _bots.addAll(botIds);
    _isLoaded = true;
    if (_seenWhileLoading.any(_bots.contains)) ref.invalidateSelf();
  }
}
