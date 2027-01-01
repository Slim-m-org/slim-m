// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The moderation queue (`GET /reports`, `PATCH /reports/{id}`), for
/// MANAGE_MESSAGES. The history beside it (`report_history_pane.dart`) also
/// opens for VIEW_MODERATION_HISTORY alone.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../members/providers/reports_controller.dart';
import 'paged_first_load.dart';
import 'report_card.dart';
import 'paged_load_more_row.dart';
import '../../widgets/settings_empty.dart';
import '../../widgets/settings_section_header.dart';
import '../../widgets/settings_sub_pages.dart';

/// The open queue, the first tab of Reports; the other one is `ReportHistoryPane`.
class OpenReportsPane extends ConsumerWidget {
  const OpenReportsPane({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final reports = ref.watch(reportsControllerProvider);
    final controller = ref.read(reportsControllerProvider.notifier);
    return AppAsyncView<List<api.Report>>(
      value: pagedFirstLoad(
        reports.items,
        loading: reports.loading,
        failure: reports.failure,
      ),
      errorMessage: 'Could not load reports.',
      onRetry: controller.refresh,
      fromTop: 0,
      data: (context, list) => ListView(
        padding: EdgeInsets.only(
          bottom: SettingsSubPages.bottomInsetOf(context),
        ),
        children: [
          if (list.isEmpty)
            const SettingsSectionCard(
              topGap: 0,
              children: [
                SettingsEmptyState(
                  icon: AppIcons.report,
                  title: 'The queue is empty',
                  detail:
                      'Reports from members land here, to resolve or dismiss.',
                ),
              ],
            )
          else
            // Keyed by id, or a shortened page hands the next report the previous card's busy state.
            for (final (i, report) in list.indexed)
              ReportCard(
                key: ValueKey(report.id),
                report: report,
                topGap: i == 0
                    ? kSettingsFirstTitleGap
                    : kSettingsSectionTopGap,
              ),
          // One trailing row when the last page came back full; see the controller.
          if (reports.more || reports.error != null)
            PagedLoadMoreRow(
              loading: reports.loading,
              error: reports.error,
              onTap: controller.loadMore,
            ),
        ],
      ),
    );
  }
}
