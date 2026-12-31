// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One operator alert as a settings row, in the list on Server health and on
/// top of Storage.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../format.dart';
import '../../settings/widgets/settings_detail_row.dart';
import '../../settings/widgets/settings_link_row.dart';
import '../providers/admin_alerts.dart';

class AdminAlertRow extends StatelessWidget {
  const AdminAlertRow({super.key, required this.alert, required this.shownOn});

  final api.AdminAlert alert;

  /// The page this row is on: an open alert dealt with elsewhere leads there.
  final String shownOn;

  @override
  Widget build(BuildContext context) {
    final pane = adminAlertPane(alert);
    return SettingsDetailRow(
      key: Key('admin-alert-${alert.kind}-${alert.subject}'),
      icon: alert.isOpen ? AppIcons.warning : AppIcons.check,
      title: adminAlertTitle(alert.kind),
      detail:
          '${alert.detail} ${formatRelativeAgeMs(alert.resolvedAt ?? alert.raisedAt)}',
      badge: alert.isOpen
          ? null
          : AppBadge(
              key: Key('admin-alert-recovered-${alert.kind}-${alert.subject}'),
              variant: AppBadgeVariant.tag,
              label: 'Recovered',
            ),
      trailing: alert.isOpen && pane != shownOn
          ? AppButton(
              label: 'View',
              semanticLabel: alert.kind == claimRequestsAlert
                  ? 'View who asks for old messages'
                  : 'View ${adminAlertTitle(alert.kind).toLowerCase()}',
              size: AppButtonSize.sm,
              onPressed: () => openSpacePane(context, pane),
            )
          : null,
    );
  }
}

/// A label for an alert kind; one this client does not know shows its raw name.
String adminAlertTitle(String kind) => switch (kind) {
  'livekit_unreachable' => 'Voice server',
  lowDiskAlert => 'Disk space',
  'sweep_failing' => 'Background job',
  'backup' => 'Backup',
  'module_breaker' || 'module_stalled' || 'module_failing' => 'Module',
  'push_relay' => 'Push relay',
  'plain_http' => 'Plain http',
  'data_key' => 'Data key',
  claimRequestsAlert => 'Old messages',
  _ => kind,
};
