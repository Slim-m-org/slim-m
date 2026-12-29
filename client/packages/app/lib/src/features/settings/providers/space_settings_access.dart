// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Who has anything in Space settings: the one answer every way in reads.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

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
  final listed = ref.watch(listedChannelRightsProvider) ?? const {};
  final ids = {
    for (final MapEntry(key: id, value: bits) in listed.entries)
      if (bits.hasPermission(Perm.manageRoles)) id,
  };
  if (ids.isEmpty) return const {};
  final roles = ref.watch(rolesProvider);
  return roles.hasValue && !roles.hasError ? ids : const {};
});

/// Whether this person has any pane there.
final spaceSettingsReachableProvider = Provider.autoDispose<bool>(
  (ref) =>
      spaceSettingsReachable(ref.watch(myPermissionsProvider)) ||
      ref.watch(channelsManagedByOverwriteProvider).isNotEmpty,
);
