// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Who has anything in Space settings, and what: the one answer the way in,
/// the pages and their tabs all read.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../permissions.dart';
import '../../../providers/admin_providers.dart';
import '../../channels/providers/channel_permissions.dart';

/// What somebody may open in Space settings. Each getter is the bit the server
/// asks for on the routes behind that part, so nothing is shown and then refused.
class SpaceAccess {
  const SpaceAccess(
    this.permissions, {
    this.isOwner = false,
    this.rolesViaOverwrite = false,
  });

  final int permissions;
  final bool isOwner;

  /// Manage roles through the overwrites of at least one channel.
  final bool rolesViaOverwrite;

  bool _has(int bit) => permissions.hasPermission(bit);

  bool get canReadReports => _has(Perm.manageMessages);
  bool get canReadHistory => canReadReports || _has(Perm.viewModerationHistory);
  bool get canInvite => _has(Perm.createInvite);
  bool get canManageRoles => _has(Perm.manageRoles);
  bool get canManageRolesAnywhere => canManageRoles || rolesViaOverwrite;
  bool get canManageServer => _has(Perm.manageServer);
  bool get canLetIn => _has(Perm.kickMembers);
  bool get canBan => _has(Perm.banMembers);
  bool get canReadDebugLogs => canManageServer || _has(Perm.readDebugLogs);

  /// Reset codes, claims of old messages and the full export.
  bool get isAdministrator => _has(Perm.administrator);

  /// Whether there is at least one page. Manage channels has none here: a
  /// channel is managed from its own menu.
  bool get hasAny =>
      isOwner ||
      isAdministrator ||
      canReadHistory ||
      canInvite ||
      canManageRolesAnywhere ||
      canManageServer ||
      canLetIn ||
      canBan ||
      canReadDebugLogs;
}

/// Whether the deployment-wide [permissions] open a page.
bool spaceSettingsReachable(int permissions) => SpaceAccess(permissions).hasAny;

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

/// Whether this person has any page there.
final spaceSettingsReachableProvider = Provider.autoDispose<bool>(
  (ref) =>
      spaceSettingsReachable(ref.watch(myPermissionsProvider)) ||
      ref.watch(channelsManagedByOverwriteProvider).isNotEmpty,
);
