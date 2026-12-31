// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Space settings pages about the server: storage and server health.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart'
    show AsyncValueX, WidgetRef;
import 'package:slimm_design_system/design_system.dart';

import '../../../../routing/space_panes.dart';
import '../../../host/providers/host.dart';
import '../../../host/screens/hosting_screen.dart';
import '../../providers/space_page_counts.dart';
import '../../providers/space_settings_access.dart';
import '../../widgets/settings_pane.dart';
import '../admin/debug_logs_screen.dart';
import '../admin/server_health_pane.dart';
import '../admin/storage_screen.dart';

List<SettingsPane> storagePage(SpaceAccess access) => [
  if (access.canManageServer)
    SettingsPane(
      id: SpacePane.storage,
      label: 'Storage',
      icon: AppIcons.storage,
      words: const ['disk', 'space left', 'free', 'full', 'usage', 'total'],
      builder: (_) => const StoragePane(),
    ),
];

/// Only for the owner of a Space that somebody else hosts.
List<SettingsPane> hostingPage(SpaceAccess access, WidgetRef ref) => [
  if (access.isOwner &&
      ref.watch(hostProvider.select((host) => host.valueOrNull != null)))
    SettingsPane(
      id: SpacePane.hosting,
      label: hostingTitle,
      icon: AppIcons.connectionRoute,
      words: const ['plan', 'closing', 'move out', 'lost password'],
      builder: (_) => const HostingPane(),
    ),
];

List<SettingsPane> serverHealthPage(SpaceAccess access, WidgetRef ref) => [
  if (access.canManageServer)
    SettingsPane(
      id: SpacePane.health,
      label: 'Server health',
      icon: AppIcons.requestLatency,
      badge: ref.watch(openAlertsCountProvider),
      words: const [
        'server metrics',
        'alerts',
        'backups',
        'background sweeps',
        'debug logs',
      ],
      builder: (_) => const ServerHealthPane(),
      subPages: {
        SpaceSubPage.logs: () => [logsSubPage()],
        SpaceSubPage.technical: () => [technicalSubPage()],
      },
    )
  else if (access.canReadDebugLogs)
    // Nothing but the logs is theirs, so the page is the logs.
    SettingsPane(
      id: SpacePane.health,
      label: 'Server health',
      icon: AppIcons.requestLatency,
      scrollable: false,
      clearsBottom: true,
      words: const ['debug logs', 'logs'],
      builder: (_) => const DebugLogsPane(),
    ),
];
