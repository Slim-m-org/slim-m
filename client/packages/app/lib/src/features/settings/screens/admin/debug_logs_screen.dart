// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The server's own logging, then the debug logs members sent to the admins,
/// newest first: `GET /debug-logs`. MANAGE_SERVER or READ_DEBUG_LOGS reads them;
/// the server logging switch and deleting need MANAGE_SERVER.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../../permissions.dart';
import '../../../../providers/admin_providers.dart';
import '../../providers/debug_logs_controller.dart';
import '../../widgets/settings_empty.dart';
import '../../widgets/settings_section_header.dart';
import '../../widgets/settings_sub_pages.dart';
import 'paged_first_load.dart';
import 'debug_log_row.dart';
import 'paged_load_more_row.dart';
import 'server_logging_section.dart';

/// The Logs page of Server health, and all of that page for who may only read logs.
class DebugLogsPane extends ConsumerWidget {
  const DebugLogsPane({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final logs = ref.watch(debugLogsControllerProvider);
    final controller = ref.read(debugLogsControllerProvider.notifier);
    final items = logs.items;
    final canManage = ref
        .watch(myPermissionsProvider)
        .hasPermission(Perm.manageServer);

    return ListView(
      padding: EdgeInsets.only(bottom: SettingsSubPages.bottomInsetOf(context)),
      children: [
        if (canManage) const ServerLoggingSection(),
        AppAsyncView<List<api.DebugLogEntry>>(
          value: pagedFirstLoad(
            items,
            loading: logs.loading,
            failure: logs.failure,
          ),
          fromTop: kSettingsSectionTopGap,
          errorMessage: 'Could not load the debug logs.',
          onRetry: controller.refresh,
          data: (context, list) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SettingsSectionCard(
                title: 'Received logs',
                description: 'Sent by members and kept for 30 days.',
                children: [
                  if (list.isEmpty)
                    const SettingsEmptyState(
                      icon: AppIcons.debugLog,
                      title: 'No debug logs received',
                    )
                  else
                    for (final entry in list)
                      DebugLogRow(
                        key: ValueKey(entry.id),
                        entry: entry,
                        canDelete: canManage,
                      ),
                ],
              ),
              if (list.isNotEmpty && (logs.more || logs.error != null))
                PagedLoadMoreRow(
                  loading: logs.loading,
                  error: logs.error,
                  onTap: controller.loadMore,
                ),
            ],
          ),
        ),
      ],
    );
  }
}
