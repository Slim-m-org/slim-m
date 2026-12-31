// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One Space settings pane on a screen of its own, for a test about the pane
/// rather than about the list around it.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_app/src/features/settings/providers/channel_permissions_selection.dart';
import 'package:slimm_app/src/features/settings/screens/admin/analytics_screen.dart';
import 'package:slimm_app/src/features/settings/screens/admin/bot_create.dart';
import 'package:slimm_app/src/features/settings/screens/admin/bots_screen.dart';
import 'package:slimm_app/src/features/settings/screens/admin/channel_permissions_screen.dart';
import 'package:slimm_app/src/features/settings/screens/admin/dock_screen.dart';
import 'package:slimm_app/src/features/settings/screens/admin/emoji_create.dart';
import 'package:slimm_app/src/features/settings/screens/admin/emoji_screen.dart';
import 'package:slimm_app/src/features/settings/screens/admin/invite_create_sheet.dart';
import 'package:slimm_app/src/features/settings/screens/admin/invites_screen.dart';
import 'package:slimm_app/src/features/settings/screens/admin/joining_screen.dart';
import 'package:slimm_app/src/features/settings/screens/admin/performance_screen.dart';
import 'package:slimm_app/src/features/settings/screens/admin/removed_members_screen.dart';
import 'package:slimm_app/src/features/settings/screens/admin/reports_screen.dart';
import 'package:slimm_app/src/features/settings/screens/admin/role_create_sheet.dart';
import 'package:slimm_app/src/features/settings/screens/admin/roles_screen.dart';
import 'package:slimm_app/src/features/settings/screens/admin/server_metrics_screen.dart';
import 'package:slimm_app/src/features/settings/screens/admin/soundboard_create.dart';
import 'package:slimm_app/src/features/settings/screens/admin/soundboard_screen.dart';
import 'package:slimm_app/src/features/settings/screens/admin/space_voice_screen.dart';
import 'package:slimm_app/src/features/settings/screens/admin/storage_screen.dart';
import 'package:slimm_app/src/features/settings/screens/admin/webhook_create.dart';
import 'package:slimm_app/src/features/settings/screens/admin/webhooks_screen.dart';
import 'package:slimm_app/src/features/settings/screens/settings_screen_scaffold.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_draft_guard.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_design_system/design_system.dart' show AppSpacing;

/// What the settings frame leaves between the last title bar button and the edge.
const _edge = SizedBox(width: AppSpacing.s16);

class _PaneScreen extends StatelessWidget {
  const _PaneScreen(
    this.title,
    this.pane, {
    this.scrollable = true,
    this.clearsBottom = false,
    this.actions,
    super.key,
  });

  final String title;
  final Widget pane;
  final bool scrollable;
  final bool clearsBottom;
  final List<Widget>? actions;

  @override
  Widget build(BuildContext context) => SettingsScreenScaffold(
    title: title,
    backTooltip: 'Back to Space settings',
    backFallback: Routes.spaceSettings,
    scrollable: scrollable,
    clearsBottom: clearsBottom,
    actions: actions,
    child: pane,
  );
}

class AnalyticsScreen extends _PaneScreen {
  const AnalyticsScreen({super.key})
    : super('Analytics', const AnalyticsPane());
}

class BotsScreen extends _PaneScreen {
  const BotsScreen({super.key})
    : super(
        'Bots',
        const BotsPane(),
        actions: const [BotCreateButton(), _edge],
      );
}

class DockScreen extends _PaneScreen {
  const DockScreen({super.key})
    : super('Modules', const DockPane(), scrollable: false);
}

class EmojiScreen extends _PaneScreen {
  const EmojiScreen({super.key})
    : super(
        'Emoji',
        const EmojiPane(),
        actions: const [EmojiCreateButton(), _edge],
      );
}

class InvitesTabScreen extends _PaneScreen {
  const InvitesTabScreen({super.key})
    : super(
        'Joining and invites',
        const InvitesPane(),
        actions: const [InviteCreateButton(), _edge],
      );
}

class JoiningScreen extends _PaneScreen {
  const JoiningScreen({super.key}) : super('Joining', const JoiningPane());
}

class PerformanceScreen extends _PaneScreen {
  const PerformanceScreen({super.key})
    : super('Messages and files', const PerformancePane());
}

class RemovedMembersScreen extends _PaneScreen {
  const RemovedMembersScreen({super.key})
    : super('Removed', const RemovedMembersPane());
}

class ReportsScreen extends _PaneScreen {
  const ReportsScreen({super.key})
    : super('Reports', const OpenReportsPane(), scrollable: false);
}

class RolesScreen extends _PaneScreen {
  const RolesScreen({super.key})
    : super(
        'Roles',
        const RolesPane(),
        scrollable: false,
        clearsBottom: true,
        actions: const [RoleCreateButton(), _edge],
      );
}

class ServerMetricsScreen extends _PaneScreen {
  const ServerMetricsScreen({super.key})
    : super('Server health', const ServerMetricsPane());
}

class SoundboardScreen extends _PaneScreen {
  const SoundboardScreen({super.key})
    : super(
        'Sounds',
        const SoundboardPane(),
        actions: const [SoundboardCreateButton(), _edge],
      );
}

class SpaceVoiceScreen extends _PaneScreen {
  const SpaceVoiceScreen({super.key}) : super('Calls', const SpaceVoicePane());
}

class StorageScreen extends _PaneScreen {
  const StorageScreen({super.key}) : super('Storage', const StoragePane());
}

class WebhooksScreen extends _PaneScreen {
  const WebhooksScreen({super.key})
    : super(
        'Webhooks',
        const WebhooksPane(),
        actions: const [WebhookCreateButton(), _edge],
      );
}

/// Its title bar goes back to the channel list first, as the settings frame's does.
class ChannelPermissionsScreen extends ConsumerWidget {
  const ChannelPermissionsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final open = openChannelPage(ref);
    return SettingsScreenScaffold(
      title: open?.title ?? 'Channels',
      backTooltip: open?.backLabel ?? 'Back to Space settings',
      backFallback: Routes.spaceSettings,
      onBack: open == null
          ? null
          : () => unawaited(_backToChannels(context, ref)),
      scrollable: false,
      child: const ChannelPermissionsPane(),
    );
  }

  Future<void> _backToChannels(BuildContext context, WidgetRef ref) async {
    if (!await draftsLetGo(context) || !context.mounted) return;
    ref.read(channelPermissionsSelectionProvider.notifier).state = null;
  }
}
