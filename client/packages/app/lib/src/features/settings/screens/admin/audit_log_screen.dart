// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Every admin change to the space, newest first: `GET /space/audit-log`.
/// Requires MANAGE_SERVER, the same bit the pane is gated on.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../../providers/server_info.dart';
import '../../../../routing/routes.dart';
import '../../../members/providers/user_profiles.dart';
import '../../../messages/widgets/message_row_identity.dart';
import '../../providers/admin_audit_filter.dart';
import '../../providers/admin_audit_folding.dart';
import '../../providers/admin_audit_log_controller.dart';
import '../../providers/admin_audit_names.dart';
import '../../providers/admin_audit_wording.dart';
import '../../widgets/admin/audit_log_filter_bar.dart';
import '../../widgets/settings_empty.dart';
import '../../widgets/settings_section_header.dart';
import '../settings_screen_scaffold.dart';
import 'audit_log_row.dart';
import 'audit_log_run.dart';
import 'paged_first_load.dart';
import 'reports_load_more_row.dart';

class AuditLogScreen extends StatelessWidget {
  const AuditLogScreen({super.key, this.targetId});

  /// A channel or other target to open the log already filtered to.
  final String? targetId;

  @override
  Widget build(BuildContext context) => SettingsScreenScaffold(
    title: 'Audit log',
    // Only a channel's settings opens the log on a target, and back returns there.
    backTooltip: targetId != null && Navigator.of(context).canPop()
        ? 'Back to channel settings'
        : 'Back to Space settings',
    backFallback: Routes.spaceSettings,
    scrollable: false,
    child: AuditLogPane(targetId: targetId),
  );
}

/// The audit log, embeddable as a Space settings pane as well as routed.
class AuditLogPane extends ConsumerWidget {
  const AuditLogPane({super.key, this.targetId});

  final String? targetId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = adminAuditLogControllerProvider(targetId);
    final log = ref.watch(provider);
    final controller = ref.read(provider.notifier);
    final items = log.items;
    // A server that cannot filter ignores the parameters, so no filter may look applied there.
    final canFilter =
        ref.watch(serverInfoProvider).valueOrNull?.supportsAuditLogFilters ??
        false;
    final filtered = canFilter && !log.filter.isEmpty;
    final names = ref.watch(adminAuditNamesProvider).withLogged(items);

    // Watched so an evicted profile re-runs the call below.
    ref.watch(batchProfilesControllerProvider);
    resolveAuthorProfiles(ref, [
      ...items.expand(_namedIds),
      if (log.filter.actorId case final actor?) actor,
    ]);

    void filterActor(String id) =>
        unawaited(controller.setFilter(log.filter.withActor(id)));
    void filterTarget(String id) =>
        unawaited(controller.setFilter(log.filter.withTarget(id)));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (canFilter) AuditLogFilterBar(initialTarget: targetId, names: names),
        Expanded(
          child: AppAsyncView<List<api.AdminChange>>(
            value: pagedFirstLoad(
              items,
              loading: log.loading,
              failure: log.failure,
            ),
            errorMessage: 'Could not load the audit log.',
            onRetry: controller.refresh,
            data: (context, list) => ListView(
              children: [
                if (list.isEmpty)
                  _Empty(
                    filtered: filtered,
                    onClear: () =>
                        unawaited(controller.setFilter(const AuditFilter())),
                  ),
                for (final day in groupAuditLog(list))
                  _AuditDay(
                    day: day,
                    names: names,
                    onFilterActor: canFilter ? filterActor : null,
                    onFilterTarget: canFilter ? filterTarget : null,
                  ),
                if (list.isNotEmpty && (log.more || log.error != null))
                  ReportsLoadMoreRow(
                    loading: log.loading,
                    error: log.error,
                    onTap: controller.loadMore,
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// One day's card, a row per change or per folded run of them.
class _AuditDay extends StatelessWidget {
  const _AuditDay({
    required this.day,
    required this.names,
    required this.onFilterActor,
    required this.onFilterTarget,
  });

  final List<List<api.AdminChange>> day;
  final AuditNames names;
  final void Function(String id)? onFilterActor;
  final void Function(String id)? onFilterTarget;

  @override
  Widget build(BuildContext context) => SettingsSectionCard(
    title: formatMessageDay(day.first.first.createdAt),
    children: [
      for (final run in day)
        if (run.length == 1)
          AuditLogRow(
            key: ValueKey(run.first.id),
            change: run.first,
            names: names,
            onFilterActor: onFilterActor,
            onFilterTarget: onFilterTarget,
          )
        else
          AuditLogRun(
            // By the newest change, since a later page only extends the run's end.
            key: ValueKey('run-${run.first.id}'),
            run: run,
            names: names,
            onFilterActor: onFilterActor,
            onFilterTarget: onFilterTarget,
          ),
    ],
  );
}

class _Empty extends StatelessWidget {
  const _Empty({required this.filtered, required this.onClear});

  final bool filtered;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) => filtered
      ? Column(
          children: [
            const SettingsEmptyState(
              icon: AppIcons.activityLog,
              title: 'No changes match these filters',
            ),
            AppButton(label: 'Clear filters', onPressed: onClear),
          ],
        )
      : const SettingsEmptyState(
          icon: AppIcons.activityLog,
          title: 'No changes recorded yet',
        );
}

Iterable<String> _namedIds(api.AdminChange change) => [
  if (change.actorId case final actor?) actor,
  if (change.action == 'role.assign' || change.action == 'role.unassign')
    ?change.targetId,
  if (change.param('kind') == 'member') ?change.param('id'),
  for (final o in change.overwrites)
    if (o.kind == 'member') o.id,
];
