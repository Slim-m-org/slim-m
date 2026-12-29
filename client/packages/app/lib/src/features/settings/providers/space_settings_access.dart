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

/// Manage roles through one channel's overwrite, which opens Channel
/// permissions alone (decision 0011, verdict 2).
final managesRolesByOverwriteProvider = Provider.autoDispose<bool>(
  (ref) => (ref.watch(myVisibleChannelsProvider).valueOrNull ?? const []).any(
    (channel) => (channel.permissions ?? 0).hasPermission(Perm.manageRoles),
  ),
);

/// Whether this person has any pane there. The channel list is only asked
/// for when the deployment-wide bits do not already answer.
final spaceSettingsReachableProvider = Provider.autoDispose<bool>(
  (ref) =>
      spaceSettingsReachable(ref.watch(myPermissionsProvider)) ||
      ref.watch(managesRolesByOverwriteProvider),
);
