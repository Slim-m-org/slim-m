// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Keeps a per-channel bot list honest: which bots are online, and which may
/// be in the channel at all.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/live_events.dart';
import '../../../providers/sync_controller.dart';

/// How long a burst of access changes settles before the bots are asked for again.
const botAccessRefetchDelay = Duration(milliseconds: 400);

/// Refetches the provider for [channelId] when a bot in its result changes
/// presence, when one did so while the fetch was in flight, when the socket
/// comes back after a gap, and after anything that can move what a bot or the
/// viewer may see there. Call [BotPresenceWatch.loaded] with the bot ids once
/// fetched.
///
/// A bot shut out of the channel is not in the result, so access changes cannot
/// be narrowed to the bots already listed.
BotPresenceWatch watchBotPresence(
  Ref ref,
  String channelId, {
  bool Function(api.ServerEvent event)? alsoWhen,
}) {
  final watch = BotPresenceWatch._();
  Timer? settle;
  final changes = ref.read(liveEventsProvider).listen((event) {
    if (alsoWhen != null && alsoWhen(event)) ref.invalidateSelf();
    if (event is api.PresenceChanged) watch._onPresence(event.userId, ref);
    if (_canMoveAccess(event, channelId)) {
      settle?.cancel();
      settle = Timer(botAccessRefetchDelay, ref.invalidateSelf);
    }
  });
  ref.onDispose(() {
    settle?.cancel();
    unawaited(changes.cancel());
  });
  ref.listen(syncControllerProvider, (previous, next) {
    if (next == SyncStatus.live && previous != SyncStatus.live) {
      ref.invalidateSelf();
    }
  });
  return watch;
}

bool _canMoveAccess(api.ServerEvent event, String channelId) => switch (event) {
  api.OverwriteChanged(channelId: final changed) => changed == channelId,
  // A move to another category arrives as an update of the channel.
  api.ChannelUpdated(:final channel) => channel.id == channelId,
  api.CategoryChanged() ||
  api.RoleChanged() ||
  api.MemberRoleChanged() ||
  api.MemberJoined() ||
  api.MemberRestored() ||
  api.MemberRemoved() ||
  api.MemberTimeoutChanged() ||
  api.OwnerChanged() ||
  api.JoinGateChanged() => true,
  _ => false,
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
