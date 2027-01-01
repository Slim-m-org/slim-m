// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Keeping what the caller may do current: which live events, reconnects and
/// expiring timeouts refetch permissions and the lists that hang off them.
library;

import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../features/channels/providers/channel_permissions.dart';
import '../features/members/providers/member_presence.dart'
    show channelMembersProvider;
import '../features/modules/providers/module_offers.dart';
import '../features/settings/providers/join_gate_providers.dart';
import 'admin_providers.dart';
import 'live_events.dart';
import 'providers.dart';

/// Refetches [rolesProvider] and [meProvider] when a role's own definition
/// changes or a member's assignment does: either can change what a role
/// means for whoever is looking at this screen right now, and the caller's
/// own permissions besides. Watched by `HomeShell` for the whole session -
/// its only watch site used to be [RolesScreen], a MANAGE_ROLES-gated modal
/// never co-mounted with any consumer of what this invalidates, so for an
/// ordinary user none of it ever ran and a permission revoked mid-session
/// stayed visibly offered until renavigation. [RolesScreen] keeps its own
/// watch as documentation of the dependency, not as the thing keeping this
/// alive.
///
/// Also, with [refreshPermissionsAfterReconnect] and
/// [timeoutExpiryWatcherProvider] beside it, the one place
/// [channelPermissionsProvider] and [myVisibleChannelsProvider] are
/// invalidated - see
/// docs/decisions/0011-per-channel-permissions.md. A role or role-assignment
/// change invalidates both bare, since either can change what the caller can
/// do (and see) in every channel at once; a self [api.MemberTimeoutChanged]
/// does the same and additionally refreshes [meProvider], closing the gap
/// where a moderator timed out mid-session kept a stale reading until some
/// unrelated refetch, and an [api.OwnerChanged] naming the caller, who now
/// holds every permission, does the same; an [api.OverwriteChanged]
/// invalidates only the one channel's permissions it names, plus the visible
/// list, since an overwrite can grant or revoke VIEW_CHANNEL and so change
/// the list's membership - and, if [channelOverwritesProvider] is already
/// mounted for that channel (its editor is open), that too, so a change from
/// elsewhere never leaves the editor showing a stale allow/deny pair.
final roleChangeWatcherProvider = Provider.autoDispose<void>((ref) {
  final selfId = ref.read(sessionProvider).tokens?.userId;
  final sub = ref
      .read(liveEventsProvider)
      .listen((event) => _applyRoleEvent(ref, event, selfId));
  ref.onDispose(() => unawaited(sub.cancel()));
});

void _applyRoleEvent(Ref ref, Object event, String? selfId) {
  if (event is api.RoleChanged || event is api.MemberRoleChanged) {
    _onRoleChanged(ref, event);
  } else if (event is api.SpaceSettingsChanged) {
    refreshModuleOffers(ref.container);
  } else if (movesOwnPermissions(event, selfId)) {
    ref.invalidate(meProvider);
    ref.invalidate(channelPermissionsProvider);
    _refreshVisibleChannels(ref);
    if (ref.exists(rolesProvider)) ref.invalidate(rolesProvider);
  } else if (event is api.JoinGateChanged &&
      (event.userId == null || event.userId == selfId)) {
    ref.invalidate(channelPermissionsProvider);
    _refreshVisibleChannels(ref);
    if (ref.exists(spaceRulesProvider)) ref.invalidate(spaceRulesProvider);
  } else if (event is api.OverwriteChanged) {
    _onOverwriteChanged(ref, event);
  }
}

/// Whether [event] moves what [selfId] may do without any role or overwrite changing.
bool movesOwnPermissions(Object event, String? selfId) => switch (event) {
  api.MemberTimeoutChanged(:final userId) ||
  api.OwnerChanged(:final userId) => userId == selfId,
  _ => false,
};

/// Refetches what a role change, timeout or hand-off missed while the socket was down would have
/// moved: the caller's own permissions and ladder place, every channel's, and the role list.
void refreshPermissionsAfterReconnect(Ref ref) {
  ref.invalidate(meProvider);
  ref.invalidate(channelPermissionsProvider);
  _refreshVisibleChannels(ref);
  refreshModuleOffers(ref.container);
  if (ref.exists(rolesProvider)) ref.invalidate(rolesProvider);
  // The rules may have been accepted on another device while the socket was down.
  if (ref.exists(spaceRulesProvider)) ref.invalidate(spaceRulesProvider);
}

/// Refetches what a timeout withheld once it runs out: the server sends no
/// event then, so the bits fetched during it would otherwise stay stale.
///
/// Armed again by every answer that still reports a timeout, so a device clock
/// that runs ahead of the server's keeps asking until the server agrees.
final timeoutExpiryWatcherProvider = Provider.autoDispose<void>((ref) {
  Timer? expiry;
  ref.onDispose(() => expiry?.cancel());
  ref.listen(meProvider, (_, me) {
    if (me.isLoading || me.hasError) return;
    expiry?.cancel();
    final until = me.valueOrNull?.timedOutUntil;
    if (until == null) return;
    final left = until - clock.now().millisecondsSinceEpoch;
    final wait = left > 0 ? Duration(milliseconds: left) : timeoutRecheckFloor;
    expiry = Timer(wait, () {
      ref.invalidate(meProvider);
      ref.invalidate(channelPermissionsProvider);
    });
  }, fireImmediately: true);
});

/// The shortest wait before a timeout that still reads as running is asked about again.
@visibleForTesting
var timeoutRecheckFloor = const Duration(seconds: 1);

// ref.invalidate on a never-watched provider mounts and fetches it.
void _refreshVisibleChannels(Ref ref) {
  if (ref.exists(myVisibleChannelsProvider)) {
    ref.invalidate(myVisibleChannelsProvider);
  }
}

void _onRoleChanged(Ref ref, Object event) {
  ref.invalidate(rolesProvider);
  ref.invalidate(meProvider);
  ref.invalidate(channelPermissionsProvider);
  _refreshVisibleChannels(ref);
  // A module-permission grant/revoke publishes RoleChanged too.
  refreshModuleOffers(ref.container);
  if (event is api.RoleChanged &&
      ref.exists(roleModulePermissionsProvider(event.roleId))) {
    ref.invalidate(roleModulePermissionsProvider(event.roleId));
  }
  if (ref.exists(allRoleModulePermissionsProvider)) {
    ref.invalidate(allRoleModulePermissionsProvider);
  }
}

void _onOverwriteChanged(Ref ref, api.OverwriteChanged event) {
  final id = event.channelId;
  ref.invalidate(channelPermissionsProvider(id));
  if (ref.exists(channelOverwritesProvider(id))) {
    ref.invalidate(channelOverwritesProvider(id));
  }
  if (ref.exists(channelOverwritesSyncedProvider(id))) {
    ref.invalidate(channelOverwritesSyncedProvider(id));
  }
  // An overwrite can grant or revoke view, so who the channel lists is now wrong.
  if (ref.exists(channelMembersProvider(id))) {
    ref.invalidate(channelMembersProvider(id));
  }
  _refreshVisibleChannels(ref);
}
