// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The operator alert list on Server health, open ones first.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../routing/routes.dart';
import '../../../routing/space_panes.dart';
import '../../../widgets/load_error_block.dart';
import '../../settings/widgets/settings_empty.dart';
import '../../settings/widgets/settings_link_row.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../providers/admin_alerts.dart';
import 'admin_alert_row.dart';
import 'data_key_confirm.dart';

const _title = 'Alerts';

class AdminAlertsCard extends ConsumerWidget {
  const AdminAlertsCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final loaded = ref.watch(adminAlertsProvider);
    final alerts = loaded.valueOrNull;
    if (alerts == null) {
      // A server without alerts answers 404 and has none to show.
      if (!loaded.hasError || loaded.error is api.NotFoundException) {
        return const SizedBox.shrink();
      }
      return SettingsSectionCard(
        title: _title,
        children: [
          LoadErrorBlock(
            message: 'Could not load the alerts.',
            onRetry: () => ref.invalidate(adminAlertsProvider),
          ),
        ],
      );
    }
    return SettingsSectionCard(
      title: _title,
      children: [
        if (alerts.alerts.isEmpty)
          const SettingsEmptyState(
            key: Key('admin-alerts-empty'),
            icon: AppIcons.check,
            title: 'Nothing needs attention.',
          ),
        for (final alert in alerts.open) ...[
          AdminAlertRow(alert: alert, shownOn: SpacePane.health),
          if (asksForDataKeyChecksum(alert)) const DataKeyConfirm(),
        ],
        for (final alert in alerts.alerts)
          if (!alert.isOpen)
            AdminAlertRow(alert: alert, shownOn: SpacePane.health),
        SettingsLinkRow(
          key: const Key('admin-alerts-notify'),
          title: 'Notify me of alerts',
          value: alerts.muted ? 'Off' : 'On',
          // Replaces: this card is itself inside a settings window.
          onTap: () =>
              context.replace(Routes.personalSettingsPane('notifications')),
        ),
      ],
    );
  }
}
