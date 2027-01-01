// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Space settings pages that read as they did before the short list: name
/// and look, roles and permissions, reports, audit and analytics.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' show WidgetRef;
import 'package:slimm_design_system/design_system.dart';

import '../../../../routing/space_panes.dart';
import '../../providers/space_page_counts.dart';
import '../../providers/space_settings_access.dart';
import '../../widgets/customize_pane.dart';
import '../../widgets/default_theme_section.dart';
import '../../widgets/settings_pane.dart';
import '../admin/analytics_screen.dart';
import '../admin/audit_log_screen.dart';
import '../admin/channel_permissions_screen.dart';
import '../admin/report_history_pane.dart';
import '../admin/reports_screen.dart';
import '../admin/role_create_sheet.dart';
import '../admin/roles_screen.dart';

List<SettingsPane> nameAndLookPage(SpaceAccess access) => [
  if (access.canManageServer)
    SettingsPane(
      id: SpacePane.look,
      label: 'Name and look',
      wide: true,
      icon: AppIcons.appearance,
      words: const ['customize', 'customise', 'branding', 'space profile'],
      builder: (_) => const CustomizePane(),
      subPages: {
        SpaceSubPage.defaultTheme: () => [defaultThemeSubPage()],
      },
    ),
];

List<SettingsPane> rolesPage(SpaceAccess access) {
  final tabs = [
    if (access.canManageRoles)
      SettingsPane(
        id: SpacePane.roles,
        label: 'Roles',
        wide: true,
        // RolesPane lays out its own two panes, which a ListView cannot bound.
        scrollable: false,
        clearsBottom: true,
        words: const ['permissions', 'role', 'moderator'],
        actions: const [
          RoleCreateButton(),
          SizedBox(width: AppSpacing.s8),
        ],
        builder: (_) => const RolesPane(),
      ),
    if (access.canManageRolesAnywhere)
      SettingsPane(
        id: SpacePane.channels,
        label: 'Channels',
        wide: true,
        scrollable: false,
        clearsBottom: true,
        words: const [
          'channel permissions',
          'overwrites',
          'private channel',
          'who can see',
          'read only',
        ],
        builder: (_) => const ChannelPermissionsPane(),
        innerPage: openChannelPage,
      ),
  ];
  return [
    if (tabs.isNotEmpty)
      SettingsPane.tabbed(
        id: SpacePane.roles,
        label: 'Roles and permissions',
        icon: AppIcons.shield,
        words: const ['rights'],
        tabs: tabs,
      ),
  ];
}

List<SettingsPane> reportsPage(SpaceAccess access, WidgetRef ref) {
  final tabs = [
    // Both page their own lists.
    if (access.canReadReports)
      SettingsPane(
        id: SpacePane.reports,
        label: 'Open',
        scrollable: false,
        clearsBottom: true,
        words: const ['open reports', 'moderation'],
        builder: (_) => const OpenReportsPane(),
      ),
    if (access.canReadHistory)
      SettingsPane(
        id: SpacePane.reportHistory,
        label: 'History',
        scrollable: false,
        clearsBottom: true,
        words: const ['moderation history', 'bans', 'removals', 'modlog'],
        builder: (_) => const ReportHistoryPane(),
      ),
  ];
  return [
    if (tabs.isNotEmpty)
      SettingsPane.tabbed(
        id: SpacePane.reports,
        label: 'Reports',
        icon: AppIcons.report,
        badge: ref.watch(openReportsCountProvider),
        words: const ['moderation'],
        tabs: tabs,
      ),
  ];
}

List<SettingsPane> auditAndAnalyticsPage(SpaceAccess access) => [
  if (access.canManageServer)
    SettingsPane.tabbed(
      id: SpacePane.auditLog,
      label: 'Audit and analytics',
      icon: AppIcons.activityLog,
      words: const ['insight'],
      tabs: [
        SettingsPane(
          id: SpacePane.auditLog,
          label: 'Audit log',
          scrollable: false,
          clearsBottom: true,
          words: const ['history', 'changes'],
          builder: (_) => const AuditLogPane(),
        ),
        SettingsPane(
          id: SpacePane.analytics,
          label: 'Analytics',
          words: const ['statistics', 'stats', 'numbers'],
          builder: (_) => const AnalyticsPane(),
        ),
      ],
    ),
];
