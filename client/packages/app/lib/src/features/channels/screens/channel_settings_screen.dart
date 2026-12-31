// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Channel settings: one place for a channel's name, topic, permission
/// overwrites, and deletion, replacing the two disconnected surfaces the
/// kebab used to open separately - a "manage channel" sheet (name, topic,
/// delete) and a picker-first route into [ChannelPermissionsPane]. Reached
/// only through the channel row's own kebab/context menu
/// (`channel_row_menu.dart`), which now offers a single "Channel
/// settings..." entry gated on holding either MANAGE_CHANNELS or
/// MANAGE_ROLES rather than two separate entries each gated on its own bit.
///
/// A [modalPage] route (docs/design/desktop-vs-mobile.md rule 5, "a place
/// with its own nav or list you return to"): the permissions section alone
/// is a whole pane, well past what a sheet or dialog is meant to carry.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_data/data.dart' show Channel, ChannelKinds;
import 'package:slimm_design_system/design_system.dart';

import '../../../permissions.dart';
import '../providers/channel_permissions.dart';
import '../../settings/providers/space_settings_access.dart';
import '../../../providers/admin_providers.dart';
import '../../../providers/server_info.dart';
import '../../../routing/routes.dart';
import '../../settings/widgets/settings_notice.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../../settings/screens/admin/channel_permissions_screen.dart';
import '../widgets/channel_settings_audit_row.dart';
import '../widgets/channel_settings_danger_zone.dart';
import '../providers/canvas_channels_supported.dart';
import '../widgets/channel_settings_call_encryption_section.dart';
import '../widgets/channel_settings_call_section.dart';
import '../widgets/channel_settings_canvas_section.dart';
import '../widgets/channel_settings_default_notification_section.dart';
import '../widgets/channel_settings_discard_canvas_section.dart';
import '../widgets/channel_settings_general_section.dart';
import '../widgets/channel_settings_join_muted_section.dart';
import '../widgets/channel_settings_private_row.dart';
import '../widgets/channel_settings_retention_row.dart';
import '../widgets/channel_settings_rooms_section.dart';
import '../widgets/channel_settings_slow_mode_section.dart';
import '../widgets/channel_settings_thread_section.dart';
import '../widgets/thread_people_section.dart';
import '../../settings/screens/settings_screen_scaffold.dart';

/// What the row's kebab hands the route: the channel, and whether it was the
/// currently open one at the moment the menu opened.
///
/// [wasOpen] is captured there rather than read back out here because
/// `GoRouterState.of`/the router's own location changes to
/// [Routes.channelSettings] itself once this route is pushed - the same
/// cause, and the same fix, as `pinned_messages_sheet.dart`'s own doc
/// comment on capturing the current channel before opening.
class ChannelSettingsRouteArgs {
  const ChannelSettingsRouteArgs({
    required this.channel,
    required this.wasOpen,
  });

  final Channel channel;
  final bool wasOpen;
}

class ChannelSettingsScreen extends StatelessWidget {
  const ChannelSettingsScreen({super.key, this.args});

  /// Null only when opened cold from a pasted URL; every in-app path
  /// supplies it.
  final ChannelSettingsRouteArgs? args;

  @override
  Widget build(BuildContext context) {
    final args = this.args;
    if (args == null) {
      return const SettingsScreenScaffold(
        title: 'Channel settings',
        backTooltip: 'Back to channels',
        backFallback: Routes.channels,
        child: SettingsNotice(message: 'No channel was selected.'),
      );
    }
    return SettingsScreenScaffold(
      title: args.channel.privateUnder == null
          ? 'Channel settings'
          : 'Thread settings',
      backTooltip: 'Back to ${args.channel.name}',
      backFallback: Routes.channel(args.channel.id),
      child: ChannelSettingsPane(channel: args.channel, wasOpen: args.wasOpen),
    );
  }
}

/// The gated section stack, top to bottom: general (name, topic) for a
/// caller holding MANAGE_CHANNELS, permission overwrites for one holding
/// MANAGE_ROLES, then a danger zone (delete) back under MANAGE_CHANNELS.
/// A temporary room has no overwrites of its own (decision 0065), so it says
/// so where the permissions would be.
///
/// These are the same bits the row's own kebab gates each half on
/// (`channel_row_menu.dart`), so a member holding only one sees exactly the
/// section their old, separate entry point would have shown them - never an
/// empty frame, and never the other half's controls.
class ChannelSettingsPane extends ConsumerWidget {
  const ChannelSettingsPane({
    super.key,
    required this.channel,
    required this.wasOpen,
  });

  final Channel channel;
  final bool wasOpen;

  bool get _isRoom => channel.roomOwnerId != null;

  /// Has no overwrites, retention or notification default: its people and the channel it belongs to decide.
  bool get _isPrivateThread => channel.privateUnder != null;

  /// All that whoever only is in a private thread has here.
  Widget _people({required bool canManage}) => ThreadPeopleSection(
    thread: channel,
    canManage: canManage,
    wasOpen: wasOpen,
  );

  List<Widget> _generalRows({
    required bool canManageRoles,
    required bool canManageServer,
    required bool canvasKinds,
    required bool auditLink,
  }) {
    final isDm = channel.kind == 'dm';
    final isVoice = channel.kind == 'voice';
    if (_isPrivateThread) {
      return [
        ChannelSlowModeSection(channel: channel),
        ChannelThreadSection(threadId: channel.id),
      ];
    }
    return [
      if (canManageRoles && !_isRoom) ChannelPrivateRow(channel: channel),
      ChannelSlowModeSection(channel: channel),
      if (!isDm) ChannelDefaultNotificationSection(channel: channel),
      if (canManageServer && !isDm) ChannelRetentionRow(channelId: channel.id),
      if (isVoice) ChannelJoinMutedSection(channel: channel),
      if (isVoice) ChannelRoomsSection(channel: channel),
      if (isVoice && canvasKinds) ChannelCanvasSection(channel: channel),
      if (channel.isCanvasChannel && canvasKinds)
        ChannelCallSection(channel: channel),
      if (channel.hostsCall && !isDm && !_isRoom)
        ChannelCallEncryptionSection(channelId: channel.id),
      if (auditLink) ChannelAuditRow(channelId: channel.id),
    ];
  }

  /// Who gets in and what they may do.
  List<Widget> _access({required bool canManageRoles}) => [
    if (canManageRoles && _isRoom)
      const SettingsNotice(
        message: "This room uses its lobby's permissions.",
        detail: 'Change them on the lobby.',
      ),
    if (_isPrivateThread)
      _people(canManage: true)
    else if (canManageRoles && !_isRoom)
      ChannelPermissionsPane(initialChannel: channel, lockChannel: true),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final permissions = ref.watch(myPermissionsProvider);
    final canManageChannels = permissions.hasPermission(Perm.manageChannels);
    // This channel's own rows may give Manage roles to someone without the deployment-wide bit.
    final canManageRoles =
        permissions.hasPermission(Perm.manageRoles) ||
        ref.watch(channelsManagedByOverwriteProvider).contains(channel.id);
    final canManageServer = permissions.hasPermission(Perm.manageServer);
    final canvasKinds = ref.watch(canvasChannelsSupportedProvider);
    final auditLink =
        canManageServer &&
        channel.kind != 'dm' &&
        (ref.watch(serverInfoProvider).valueOrNull?.supportsAuditLogFilters ??
            false);

    if (_isPrivateThread && !canManageChannels) {
      return _people(canManage: false);
    }
    if (!canManageChannels && !canManageRoles) {
      if (ref.watch(listedChannelRightsProvider) == null) {
        return const Center(child: AppSpinner(size: AppSpinnerSize.lg));
      }
      return const SettingsNotice(
        message: "None of your roles grant access to this channel's settings.",
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // One card: the owner read three separate cards as one list of general settings.
        if (canManageChannels)
          ChannelGeneralSection(
            channel: channel,
            hasTopic: !_isPrivateThread,
            rows: _generalRows(
              canManageRoles: canManageRoles,
              canManageServer: canManageServer,
              canvasKinds: canvasKinds,
              auditLink: auditLink,
            ),
          ),
        // Without the general card the link still needs a place.
        if (!canManageChannels && auditLink)
          SettingsSectionCard(
            children: [ChannelAuditRow(channelId: channel.id)],
          ),
        ..._access(canManageRoles: canManageRoles),
        if (canManageChannels)
          ChannelDangerZoneSection(
            channel: channel,
            wasOpen: wasOpen,
            leadingRows: [
              if (channel.kind == 'voice' &&
                  canvasKinds &&
                  permissions.hasPermission(Perm.manageCanvas))
                ChannelDiscardCanvasSection(channel: channel),
            ],
          ),
      ],
    );
  }
}
