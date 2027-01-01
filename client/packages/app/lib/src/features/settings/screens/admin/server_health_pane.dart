// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How the server is doing: alerts, backups, what it runs on, the automatic
/// clean-up, and the logs and numbers one row away. MANAGE_SERVER; the logs
/// also open for READ_DEBUG_LOGS.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../../providers/admin_providers.dart';
import '../../../../routing/space_panes.dart';
import '../../../admin_alerts/widgets/admin_alerts_card.dart';
import '../../../admin_alerts/widgets/backup_status_card.dart';
import '../../../admin_setup/widgets/capacity_card.dart';
import '../../providers/space_settings.dart';
import '../../widgets/settings_link_row.dart';
import '../../widgets/settings_section_header.dart';
import '../../widgets/settings_sub_pages.dart';
import 'clean_up_fold.dart';
import 'debug_logs_screen.dart';
import 'server_logging_section.dart';
import 'technical_details_pane.dart';

const _backLabel = 'Back to Server health';

SettingsSubPage logsSubPage() => SettingsSubPage(
  id: SpaceSubPage.logs,
  urlId: SpaceSubPage.logs,
  title: 'Logs',
  backLabel: _backLabel,
  builder: (_) => const DebugLogsPane(),
);

SettingsSubPage technicalSubPage() => SettingsSubPage(
  id: SpaceSubPage.technical,
  urlId: SpaceSubPage.technical,
  title: 'Technical details',
  backLabel: _backLabel,
  builder: (_) => const TechnicalDetailsPane(),
);

class ServerHealthPane extends ConsumerWidget {
  const ServerHealthPane({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final storage = ref.watch(spaceStorageProvider);
    final logging = ref.watch(spaceSettingsProvider).valueOrNull?.debugLogging;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const AdminAlertsCard(),
        AppAsyncView<api.SpaceStorage>(
          value: AppAsyncState(data: storage.valueOrNull, error: storage.error),
          fromTop: kSettingsSectionTopGap,
          errorMessage: 'Could not load the backups and the clean-up.',
          onRetry: () => ref.invalidate(spaceStorageProvider),
          data: (context, value) => BackupStatusCard(backup: value.backup),
        ),
        const CapacityCard(),
        SettingsSectionCard(
          children: [
            // Loads and fails with the backups above, where the retry is.
            if (storage.valueOrNull?.sweeps case final sweeps?)
              CleanUpFold(sweeps: sweeps),
            SettingsLinkRow(
              title: 'Logs',
              value: logging == null ? null : serverLogModeLabel(logging),
              onTap: () => SettingsSubPages.of(context).push(logsSubPage()),
            ),
            SettingsLinkRow(
              title: 'Technical details',
              onTap: () =>
                  SettingsSubPages.of(context).push(technicalSubPage()),
            ),
          ],
        ),
      ],
    );
  }
}
