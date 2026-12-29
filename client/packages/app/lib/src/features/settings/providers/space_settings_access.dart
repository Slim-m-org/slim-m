// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Who has anything in Space settings: the one answer every way in reads.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show Channel;

import '../../../permissions.dart';
import '../../../providers/admin_providers.dart';
import '../../channels/providers/channel_permissions.dart';

/// Whether the deployment-wide [permissions] carry a bit that gates a pane.
bool spaceSettingsReachable(int permissions) =>
    permissions.hasPermission(Perm.manageMessages) ||
    permissions.hasPermission(Perm.viewModerationHistory) ||
    permissions.hasPermission(Perm.createInvite) ||
    permissions.hasPermission(Perm.manageRoles) ||
    permissions.hasPermission(Perm.manageServer) ||
    permissions.hasPermission(Perm.manageChannels) ||
    permissions.hasPermission(Perm.kickMembers) ||
    permissions.hasPermission(Perm.banMembers) ||
    permissions.hasPermission(Perm.readDebugLogs);

/// The channels where only their own overwrites give Manage roles, once the
/// server has also shown the role list their permission grid is built from. A
/// server that keeps the list from such a person opens no way in.
final channelsManagedByOverwriteProvider = Provider.autoDispose<Set<String>>((
  ref,
) {
  if (ref.watch(myPermissionsProvider).hasPermission(Perm.manageRoles)) {
    return const {};
  }
  final channels = ref.watch(myVisibleChannelsProvider).valueOrNull;
  final ids = {
    for (final channel in channels ?? const <Channel>[])
      if ((channel.permissions ?? 0).hasPermission(Perm.manageRoles))
        channel.id,
  };
  if (ids.isEmpty || !ref.watch(rolesProvider).hasValue) return const {};
  return ids;
});

/// Whether this person has any pane there. The channel list is only asked
/// for when the deployment-wide bits do not already answer.
final spaceSettingsReachableProvider = Provider.autoDispose<bool>(
  (ref) =>
      spaceSettingsReachable(ref.watch(myPermissionsProvider)) ||
      ref.watch(channelsManagedByOverwriteProvider).isNotEmpty,
);
