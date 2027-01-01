// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The History tab beside the open-reports queue: `GET /reports/history`'s
/// merged feed of resolved reports and `moderation_audit_log` entries -
/// docs/decisions/0015-moderation-audit-log.md's audit trail, finally
/// reachable from the app (MOD4). Requires MANAGE_MESSAGES or
/// VIEW_MODERATION_HISTORY.
///
/// A plain `ListView.separated`, matching the open queue's own idiom and
/// never eager: the audit log grows without bound, and building every row up
/// front is the exact mistake fixed twice elsewhere this week (the
/// pins/threads sheets, and the emoji catalog, whose eager build fired
/// hundreds of concurrent image fetches).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../../permissions.dart';
import '../../../../providers/admin_providers.dart' show myPermissionsProvider;
import '../../../../routing/space_panes.dart';
import '../../../members/providers/moderation_history_controller.dart';
import '../../../members/providers/user_profiles.dart';
import '../../widgets/settings_empty.dart';
import '../../widgets/settings_link_row.dart';
import '../../widgets/settings_section_header.dart';
import '../../widgets/settings_sub_pages.dart';
import 'paged_first_load.dart';
import 'report_history_row.dart';
import 'paged_load_more_row.dart';

/// [resolveAuthorProfiles] is called here for the whole page already on
/// screen, the same shape `pinned_messages_sheet.dart` uses, rather than per
/// row: it skips ids already known, so a rebuild that named no new id costs
/// nothing, and one batched call never fires the pile of concurrent fetches
/// a per-row request would.
class ReportHistoryPane extends ConsumerWidget {
  const ReportHistoryPane({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final history = ref.watch(moderationHistoryControllerProvider);
    final controller = ref.read(moderationHistoryControllerProvider.notifier);
    final items = history.items;

    // Watched so a cleared or evicted profile re-runs the call below.
    ref.watch(batchProfilesControllerProvider);
    final canReadAuditLog = ref
        .watch(myPermissionsProvider)
        .hasPermission(Perm.manageServer);
    // See this pane's own class doc for why this call sits here.
    resolveAuthorProfiles(ref, items.expand(_namedIds));

    return AppAsyncView<List<api.ModerationHistoryItem>>(
      value: pagedFirstLoad(
        items,
        loading: history.loading,
        failure: history.failure,
      ),
      errorMessage: 'Could not load the moderation history.',
      onRetry: controller.refresh,
      fromTop: 0,
      data: (context, list) => ListView(
        padding: EdgeInsets.only(
          bottom: SettingsSubPages.bottomInsetOf(context),
        ),
        children: [
          SettingsSectionCard(
            topGap: 0,
            children: [
              if (list.isEmpty)
                const SettingsEmptyState(
                  icon: AppIcons.activityLog,
                  title: 'Nothing has happened here yet',
                )
              else
                for (final item in list)
                  ReportHistoryRow(
                    key: ValueKey('${item.cursorKind}:${item.id}'),
                    item: item,
                  ),
            ],
          ),
          // One trailing row when the last page came back full; see the controller.
          if (history.more || history.error != null)
            PagedLoadMoreRow(
              loading: history.loading,
              error: history.error,
              onTap: controller.loadMore,
            ),
          if (canReadAuditLog)
            SettingsSectionCard(
              children: [
                SettingsLinkRow(
                  icon: AppIcons.activityLog,
                  title: 'Audit log',
                  detail: 'What admins changed in this Space.',
                  onTap: () => openSpacePane(context, SpacePane.auditLog),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

Iterable<String> _namedIds(api.ModerationHistoryItem item) => switch (item) {
  api.AuditLogHistoryEntry(:final actorId, :final subjectId) => [
    if (actorId != null) actorId,
    subjectId,
  ],
  api.ResolvedReportHistoryEntry(
    :final resolvedBy,
    :final subjectKind,
    :final subjectId,
    :final subjectAuthorId,
  ) =>
    [
      if (resolvedBy != null) resolvedBy,
      if (subjectKind == api.ReportSubject.user)
        subjectId
      else if (subjectAuthorId != null)
        subjectAuthorId,
    ],
};
