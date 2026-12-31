// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a sync connection does the moment it goes live.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_data/data.dart';

import '../../features/auth/providers/account_state_refresh.dart';
import '../../features/channels/providers/mounted_channels.dart';
import '../../features/channels/providers/open_channel_rehydrate.dart';
import '../../features/channels/providers/pins_controller.dart';
import '../../features/messages/providers/failed_send_retry.dart';
import '../../features/members/providers/member_presence.dart';
import '../../providers/admin_providers.dart';
import '../../providers/effective_me.dart';
import '../../providers/server_info.dart';
import 'sync_ephemeral_reset.dart';
import 'sync_failure.dart';
import 'shown_sync_status.dart';
import 'sync_settling.dart';
import 'sync_status.dart';

/// Refreshes what a reconnect may have missed, permissions included, clears the failure flags and
/// resends unsent messages.
void afterSyncLive(
  Ref ref,
  MessageStore store, {
  required bool reconnect,
  required bool Function() isCurrent,
}) {
  // A read still out after a silence went to a server that never got it.
  final wasSilent = ref.read(saysOfflineProvider);
  ref.read(syncResyncProvider.notifier).state++;
  ref.read(syncSettlingProvider.notifier).end();
  refreshAccountNotificationState(ref, reconnect: reconnect);
  if (reconnect) {
    refreshRosterAfterReconnect(ref);
    refreshPermissionsAfterReconnect(ref);
    rehydrateOpenChannels(ref.read);
    rereadOpenPins(ref);
  } else {
    _rereadFailed(ref, wasSilent: wasSilent);
  }
  recoverOpenChannels(ref.read);
  refreshPresenceOnLive(ref);
  refreshDmCallsOnLive(ref);
  refreshServerInfo(ref, reconnect: reconnect);
  ref.read(hasFailedSinceLiveProvider.notifier).state = false;
  ref.read(connectStalledProvider.notifier).state = false;
  ref.read(syncFailureProvider.notifier).state = null;
  // A DB read failure here must not read as this connect itself having failed; retryMessage's own catch already covers a failed resend.
  unawaited(
    retryFailedSends(
      ref.read,
      store,
      isCurrent: isCurrent,
    ).catchError(ignoreError(LogTag.sync, 'resend unsent messages')),
  );
}

/// The first connection has no gap to make up, only reads that failed before it.
void _rereadFailed(Ref ref, {required bool wasSilent}) {
  bool lost(AsyncValue<Object?> read) =>
      read.hasError || wasSilent && read.isLoading && !read.hasValue;
  if (ref.exists(membersProvider) && lost(ref.read(membersProvider))) {
    refreshRosterAfterReconnect(ref);
  }
  if (ref.exists(meProvider) && lost(ref.read(meProvider))) {
    refreshPermissionsAfterReconnect(ref);
  }
  for (final id in ref.read(mountedChannelsProvider).openChannelIds) {
    final roster = channelMembersProvider(id);
    if (ref.exists(roster) && lost(ref.read(roster))) ref.invalidate(roster);
    final pins = pinsControllerProvider(id);
    if (ref.exists(pins) && ref.read(pins).failed) {
      unawaited(ref.read(pins.notifier).refresh());
    }
  }
}

/// Pin frames are never replayed, so a channel that stayed open rereads its pins.
void rereadOpenPins(Ref ref) {
  for (final id in ref.read(mountedChannelsProvider).openChannelIds) {
    final pins = pinsControllerProvider(id);
    if (ref.exists(pins)) unawaited(ref.read(pins.notifier).refresh());
  }
}
