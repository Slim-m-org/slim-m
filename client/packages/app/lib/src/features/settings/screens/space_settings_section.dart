// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Everything that changes the Space rather than the person: the reports
/// queue, invites, roles, channel permission overwrites, who can join, and
/// the Space's custom emoji - as the pane groups [SpaceSettingsScreen]'s
/// nav-and-pane scaffold renders.
///
/// This used to be a single scroll of chevron rows, each pushing a separate
/// admin route, which read as a different app from personal settings'
/// nav-and-pane split and cost a full navigation to glance at any one area.
/// The panes embed the same admin surfaces beside the nav on a wide window;
/// each still names its route as [SettingsPane.compactRoute], so a phone
/// keeps the real, deep-linkable screens and the routes stay reachable.
///
/// Configuration used to also carry the running-server panes, which mixed what
/// the Space *is* with how it is *running*. Those sit under `Limits` (what
/// bounds the Space) and `Insight` (what happened in it); both are gated on
/// MANAGE_SERVER, so each appears and disappears as a unit like Addons.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../permissions.dart';
import '../../../providers/admin_providers.dart';
import '../../channels/providers/channel_permissions.dart';
import '../../join_wait/providers/join_requests.dart';
import '../../move_server/providers/import_offer.dart';
import '../../move_server/providers/move_server_news.dart';
import '../../move_server/screens/move_server_screen.dart';
import '../../../routing/routes.dart';
import 'admin/account_recovery_screen.dart';
import 'admin/analytics_screen.dart';
import 'admin/audit_log_screen.dart';
import 'admin/debug_logs_screen.dart';
import 'admin/bots_screen.dart';
import 'admin/channel_permissions_screen.dart';
import '../widgets/admin/channel_permissions_heading.dart';
import 'admin/dock_screen.dart';
import 'admin/emoji_create.dart';
import 'admin/emoji_screen.dart';
import 'admin/soundboard_create.dart';
import 'admin/soundboard_screen.dart';
import 'admin/export_screen.dart';
import 'admin/invites_screen.dart';
import 'admin/joining_screen.dart';
import '../widgets/customize_pane.dart';
import 'admin/performance_screen.dart';
import 'admin/space_voice_screen.dart';
import 'admin/last_online_pane.dart';
import 'admin/removed_members_screen.dart';
import 'admin/reports_screen.dart';
import 'admin/role_create_sheet.dart';
import 'admin/roles_screen.dart';
import 'admin/server_metrics_screen.dart';
import 'admin/storage_screen.dart';
import 'admin/webhooks_screen.dart';
import '../widgets/settings_pane_body.dart' show kSettingsWidePaneInset;
import '../widgets/settings_panes.dart';
import '../../../action_labels.dart';

/// Whether [permissions] carries any of the bits that gate a pane here.
/// Shared with the rail's Space menu, which must hide its own entry point on
/// exactly this condition rather than open onto a screen with nothing on it.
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

/// Each pane is gated on the server bit its surface requires, per `GET /me`'s
/// base permissions, rather than shown and left to answer 403: a member
/// without MANAGE_ROLES should not see role editing exists at all.
/// A group with none of its panes visible is dropped whole.
List<SettingsPaneGroup> spaceSettingsPaneGroups(
  BuildContext context,
  WidgetRef ref,
) {
  final permissions = ref.watch(myPermissionsProvider);
  // Unlike Roles (deployment-wide), this pane also opens via one overwrite.
  final visibleChannels =
      ref.watch(myVisibleChannelsProvider).valueOrNull ?? const [];
  final isOwner = ref.watch(roleLadderProvider).isOwner;
  final hasImport = isOwner && ref.watch(hasImportProvider);
  // Search finds an import while the Space is new, in case "Next steps" was hidden.
  final canImport =
      hasImport || (isOwner && ref.watch(spaceIsNewProvider) == true);
  final access = _SpaceAccess(
    permissions,
    hasImport: hasImport,
    canImport: canImport,
    waiting: ref.watch(joinRequestCountProvider),
    rolesViaOverwrite: visibleChannels.any(
      (c) => (c.permissions ?? 0).hasPermission(Perm.manageRoles),
    ),
  );

  final groups = [
    _moderationGroup(access),
    _accessGroup(access),
    _configurationGroup(access),
    _limitsGroup(access),
    _insightGroup(access),
    _addonsGroup(access),
  ];
  return [
    for (final group in groups)
      if (group.panes.isNotEmpty) group,
  ];
}

/// The permission gates every pane group here is built from.
class _SpaceAccess {
  _SpaceAccess(
    this.permissions, {
    required this.hasImport,
    required this.canImport,
    required this.waiting,
    required this.rolesViaOverwrite,
  });

  final int permissions;
  final bool hasImport;
  final bool canImport;

  /// How many people wait to be let in, as far as the viewer may know.
  final int waiting;
  final bool rolesViaOverwrite;

  bool get canModerate =>
      permissions.hasPermission(Perm.manageMessages) ||
      permissions.hasPermission(Perm.viewModerationHistory);
  bool get canInvite => permissions.hasPermission(Perm.createInvite);
  bool get canManageRoles => permissions.hasPermission(Perm.manageRoles);
  bool get canManageServer => permissions.hasPermission(Perm.manageServer);
  bool get canLetIn => permissions.hasPermission(Perm.kickMembers);
  bool get canReadDebugLogs =>
      canManageServer || permissions.hasPermission(Perm.readDebugLogs);
  bool get canBan => permissions.hasPermission(Perm.banMembers);
  bool get canIssueResetCodes => permissions.hasPermission(Perm.administrator);
  bool get canManageRolesAnywhere => canManageRoles || rolesViaOverwrite;
}

SettingsPaneGroup _moderationGroup(_SpaceAccess access) {
  return SettingsPaneGroup(
    label: 'Moderation',
    panes: [
      if (access.canModerate)
        SettingsPane(
          id: 'reports',
          label: 'Reports',
          icon: AppIcons.report,
          compactRoute: Routes.adminReports,
          // The queue pages its own list; see ReportsScreen's same pair.
          scrollable: false,
          builder: (_) =>
              ReportsPane(historyOnly: reportsHistoryOnly(access.permissions)),
        ),
      if (access.canBan)
        SettingsPane(
          id: 'removed-members',
          wide: true,
          label: 'Removed members',
          icon: AppIcons.signOut,
          compactRoute: Routes.adminRemovedMembers,
          builder: (_) => const RemovedMembersPane(),
        ),
    ],
  );
}

SettingsPaneGroup _accessGroup(_SpaceAccess access) {
  return SettingsPaneGroup(
    label: 'Access',
    panes: [
      // Whoever may let people in reads the list, and MANAGE_SERVER the settings; gated inside.
      if (access.canLetIn || access.canManageServer)
        SettingsPane(
          id: 'joining',
          wide: true,
          label: 'Joining',
          icon: AppIcons.members,
          badge: access.waiting > 0 ? '${access.waiting}' : null,
          compactRoute: Routes.adminJoining,
          builder: (_) => const JoiningPane(),
        ),
      // MANAGE_SERVER too: who may invite lives in this pane, gated inside.
      if (access.canInvite || access.canManageServer)
        SettingsPane(
          id: 'invites',
          wide: true,
          label: 'Invites',
          icon: AppIcons.invite,
          compactRoute: Routes.adminInvites,
          builder: (_) => const InvitesPane(),
        ),
      if (access.canManageServer)
        SettingsPane(
          id: 'last-online',
          label: 'Last online',
          icon: AppIcons.clock,
          compactRoute: Routes.adminLastOnline,
          builder: (_) => const LastOnlinePane(),
        ),
      // ADMINISTRATOR, matching the route it opens; see AccountRecoveryPane.
      if (access.canIssueResetCodes)
        SettingsPane(
          id: 'account-recovery',
          label: 'Account recovery',
          icon: AppIcons.resetCode,
          compactRoute: Routes.adminAccountRecovery,
          builder: (_) => const AccountRecoveryPane(),
        ),
    ],
  );
}

SettingsPaneGroup _configurationGroup(_SpaceAccess access) {
  return SettingsPaneGroup(
    label: 'Configuration',
    panes: [
      if (access.canManageServer)
        SettingsPane(
          id: 'customize',
          wide: true,
          label: 'Customize',
          icon: AppIcons.appearance,
          builder: (_) => const CustomizePane(),
        ),
      if (access.canImport)
        SettingsPane(
          id: 'move-server',
          label: moveServerTitle,
          icon: AppIcons.moveIntoCategory,
          compactRoute: Routes.adminMoveServer,
          listed: access.hasImport,
          keptWhileOpen: true,
          builder: (_) => const MoveServerPane(),
        ),
      if (access.canManageRoles)
        SettingsPane(
          id: 'roles',
          label: 'Roles',
          icon: AppIcons.shield,
          compactRoute: Routes.adminRoles,
          wide: true,
          // RolesPane lays out its own two panes, which a ListView cannot bound.
          scrollable: false,
          // Its lists pad their own ends, so rows scroll to the pane's edge.
          padding: kSettingsWidePaneInset.copyWith(bottom: 0),
          actions: const [
            RoleCreateButton(),
            SizedBox(width: AppSpacing.s8),
          ],
          builder: (_) => const RolesPane(),
        ),
      if (access.canManageRolesAnywhere)
        SettingsPane(
          id: 'channel-permissions',
          wide: true,
          label: 'Channel permissions',
          icon: AppIcons.permissions,
          compactRoute: Routes.adminOverwrites,
          scrollable: false,
          builder: (_) => const ChannelPermissionsPane(),
          headingBuilder: (context, onClose) =>
              ChannelPermissionsHeading(onClose: onClose),
        ),
      if (access.canManageServer)
        SettingsPane(
          id: 'emoji',
          wide: true,
          label: 'Emoji',
          icon: AppIcons.smile,
          compactRoute: Routes.adminEmoji,
          actions: const [
            EmojiCreateButton(),
            SizedBox(width: AppSpacing.s8),
          ],
          builder: (_) => const EmojiPane(),
        ),
      if (access.canManageServer)
        SettingsPane(
          id: 'soundboard',
          wide: true,
          label: 'Soundboard',
          icon: AppIcons.soundboard,
          compactRoute: Routes.adminSoundboard,
          actions: const [
            SoundboardCreateButton(),
            SizedBox(width: AppSpacing.s8),
          ],
          builder: (_) => const SoundboardPane(),
        ),
    ],
  );
}

// What bounds the Space; Export closes it because it is ADMINISTRATOR only, unlike its MANAGE_SERVER neighbours.
SettingsPaneGroup _limitsGroup(_SpaceAccess access) {
  return SettingsPaneGroup(
    label: ActionLabels.limitsGroup,
    panes: [
      if (access.canManageServer)
        SettingsPane(
          id: 'space-voice',
          label: ActionLabels.spaceVoice,
          icon: AppIcons.voice,
          compactRoute: Routes.adminSpaceVoice,
          builder: (_) => const SpaceVoicePane(),
        ),
      if (access.canManageServer)
        SettingsPane(
          id: 'retention',
          label: ActionLabels.retentionAndLimits,
          icon: AppIcons.performance,
          compactRoute: Routes.adminPerformance,
          builder: (_) => const PerformancePane(),
        ),
      if (access.canManageServer)
        SettingsPane(
          id: 'storage',
          label: 'Storage',
          icon: AppIcons.storage,
          compactRoute: Routes.adminStorage,
          builder: (_) => const StoragePane(),
        ),
      // ADMINISTRATOR, matching the route it opens; see ExportPane.
      if (access.canIssueResetCodes)
        SettingsPane(
          id: 'export',
          label: 'Export',
          icon: AppIcons.download,
          compactRoute: Routes.adminExport,
          builder: (_) => const ExportPane(),
        ),
    ],
  );
}

SettingsPaneGroup _insightGroup(_SpaceAccess access) {
  return SettingsPaneGroup(
    label: ActionLabels.insightGroup,
    panes: [
      if (access.canManageServer)
        SettingsPane(
          id: 'analytics',
          label: 'Analytics',
          icon: AppIcons.analytics,
          compactRoute: Routes.adminAnalytics,
          builder: (_) => const AnalyticsPane(),
        ),
      if (access.canManageServer)
        SettingsPane(
          id: 'server-metrics',
          label: 'Server metrics',
          icon: AppIcons.requestLatency,
          compactRoute: Routes.adminServerMetrics,
          builder: (_) => const ServerMetricsPane(),
        ),
      if (access.canManageServer)
        SettingsPane(
          id: 'audit-log',
          label: 'Audit log',
          icon: AppIcons.activityLog,
          compactRoute: Routes.adminAuditLog,
          scrollable: false,
          builder: (_) => const AuditLogPane(),
        ),
      if (access.canReadDebugLogs)
        SettingsPane(
          id: 'debug-logs',
          label: 'Debug logs',
          icon: AppIcons.debugLog,
          compactRoute: Routes.adminDebugLogs,
          scrollable: false,
          builder: (_) => const DebugLogsPane(),
        ),
    ],
  );
}

// Both extend the Space from outside it, rather than configuring it.
SettingsPaneGroup _addonsGroup(_SpaceAccess access) {
  return SettingsPaneGroup(
    label: 'Addons',
    panes: [
      if (access.canManageServer)
        SettingsPane(
          id: 'dock',
          label: 'Modules',
          icon: AppIcons.dock,
          compactRoute: Routes.adminDock,
          scrollable: false,
          builder: (_) => const DockPane(),
        ),
      if (access.canManageServer)
        SettingsPane(
          id: 'bots',
          label: 'Bots',
          icon: AppIcons.botAction,
          compactRoute: Routes.adminBots,
          builder: (_) => const BotsPane(),
        ),
      if (access.canManageServer)
        SettingsPane(
          id: 'webhooks',
          label: 'Webhooks',
          icon: AppIcons.webhook,
          compactRoute: Routes.adminWebhooks,
          builder: (_) => const WebhooksPane(),
        ),
    ],
  );
}
