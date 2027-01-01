// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How full the disk is, what fills it and where to do something about it:
/// `GET /space/storage`. The rest of that answer, sweeps and backups, is on
/// Server health.
/// Requires MANAGE_SERVER, the same bit `/space/settings`, Emoji, Performance
/// and Analytics all require.
///
/// Always computed, unlike `AnalyticsPane`: there is no recording toggle, so
/// this mirrors that screen's overall shape (a scaffold plus an
/// `AppAsyncView`) without its on/off gate.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../../format.dart';
import '../../../../providers/admin_providers.dart';
import '../../../../providers/server_info.dart';
import '../../../../routing/space_panes.dart';
import '../../../admin_alerts/providers/admin_alerts.dart';
import '../../../admin_alerts/widgets/admin_alert_row.dart';
import '../../../admin_setup/providers/admin_setup_controller.dart';
import '../../widgets/settings_link_row.dart';
import '../../widgets/settings_meter_row.dart';
import '../../widgets/settings_refresh_button.dart';
import '../../widgets/settings_section_header.dart';
import '../../widgets/smaller_files_card.dart';
import 'storage_usage_card.dart';

/// The storage view, embeddable as a Space settings pane as well as routed.
class StoragePane extends ConsumerWidget {
  const StoragePane({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final storage = ref.watch(spaceStorageProvider);
    final lowDisk = ref.watch(lowDiskAlertProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (lowDisk != null)
          SettingsSectionCard(
            children: [
              AdminAlertRow(alert: lowDisk, shownOn: SpacePane.storage),
            ],
          ),
        AppAsyncView<api.SpaceStorage>(
          value: AppAsyncState(data: storage.valueOrNull, error: storage.error),
          fromTop: lowDisk == null
              ? kSettingsFirstCardGap
              : kSettingsSectionTopGap,
          errorMessage: 'Could not load storage usage.',
          onRetry: () => ref.invalidate(spaceStorageProvider),
          data: (context, value) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _DiskCard(storage: value),
              SettingsSectionCard(
                children: [
                  SettingsLinkRow(
                    title: 'Retention and compression',
                    detail: 'Set message retention and photo compression.',
                    onTap: () => openSpacePane(context, SpacePane.files),
                  ),
                ],
              ),
              const SmallerFilesCard(),
              StorageUsageCard(storage: value),
            ],
          ),
        ),
      ],
    );
  }
}

class _DiskCard extends ConsumerWidget {
  const _DiskCard({required this.storage});

  final api.SpaceStorage storage;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final used = storage.databaseBytes + storage.attachmentBytes;
    final total = 'of ${formatByteSize(used)}';
    return SettingsSectionCard(
      title: 'On disk',
      trailing: SettingsRefreshButton(
        label: 'Refresh storage usage',
        onPressed: () {
          ref.invalidate(spaceStorageProvider);
          ref.invalidate(spaceSetupProvider);
        },
      ),
      children: [
        // A hosted Space does not know the machine it is on.
        if (!ref.watch(managedServerProvider)) const _AvailableRow(),
        SettingsMeterRow(label: 'Total used', value: formatByteSize(used)),
        SettingsMeterRow(
          label: 'Database',
          value: formatByteSize(storage.databaseBytes),
          of: total,
          fraction: meterFraction(storage.databaseBytes, used),
        ),
        SettingsMeterRow(
          label: 'Attachments',
          value: formatByteSize(storage.attachmentBytes),
          of: total,
          fraction: meterFraction(storage.attachmentBytes, used),
        ),
        SettingsMeterRow(
          label: 'Reclaimable',
          value: formatByteSize(storage.databaseReclaimableBytes),
          of: 'of ${formatByteSize(storage.databaseBytes)} database',
          fraction: meterFraction(
            storage.databaseReclaimableBytes,
            storage.databaseBytes,
          ),
          description: 'Reused automatically by the database.',
        ),
      ],
    );
  }
}

/// Room left on the volume, which the capacity report has and `/space/storage` has not.
class _AvailableRow extends ConsumerWidget {
  const _AvailableRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final setup = ref.watch(spaceSetupProvider);
    final free = setup.valueOrNull?.capacity.diskFreeBytes;
    final total = setup.valueOrNull?.capacity.diskTotalBytes;
    return SettingsMeterRow(
      label: 'Available',
      value: free != null
          ? formatByteSize(free)
          : setup.isLoading
          ? '...'
          : 'unknown',
      of: free == null || total == null ? null : 'of ${formatByteSize(total)}',
      // The server's own rule for a low disk, which the operator can change.
      warn: ref.watch(lowDiskAlertProvider) != null,
    );
  }
}
