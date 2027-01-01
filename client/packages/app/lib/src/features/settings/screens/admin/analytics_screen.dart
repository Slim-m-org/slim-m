// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Space usage analytics: `GET`/`PATCH /space/analytics`. Requires
/// MANAGE_SERVER, the same bit `/space/settings` and the Emoji screen use.
///
/// Off by default on every deployment; see
/// `docs/decisions/0008-space-analytics.md`. The toggle is the whole
/// feature's on switch, and nothing below it is computed while it reads
/// off, including the counts this file derives on read rather than
/// records: the point is that the feature does not run at all until asked
/// for, not only that a background job is paused.
///
/// Off, the numbers' place holds a ghost of them ([AnalyticsGhostPreview]), so
/// the switch is not a blind leap. Storage by member stands on Storage and the
/// memory samples on Server health, Technical details.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../../providers/admin_providers.dart';
import '../../../../providers/providers.dart';
import '../../../../format.dart' show formatByteSize;
import '../../../../widgets/optimistic_setting_state.dart';
import '../../../../widgets/run_guarded.dart';
import '../../widgets/settings_meter_row.dart';
import '../../widgets/settings_save_feedback.dart';
import '../../widgets/settings_section_header.dart';
import '../../widgets/settings_toggle_row.dart';
import 'analytics_charts.dart';
import 'analytics_ghost.dart';

/// The toggle and stats themselves, embeddable as a Space settings pane as
/// well as routed.
class AnalyticsPane extends ConsumerStatefulWidget {
  const AnalyticsPane({super.key});

  @override
  ConsumerState<AnalyticsPane> createState() => _AnalyticsPaneState();
}

class _AnalyticsPaneState extends ConsumerState<AnalyticsPane>
    with
        GuardedActionState<AnalyticsPane>,
        OptimisticSettingState<AnalyticsPane, bool> {
  Future<void> _setEnabled(bool value) => saveOptimistic(
    value,
    whatFailed: value ? 'turn analytics on' : 'turn analytics off',
    action: () => ref.read(apiProvider).setSpaceAnalyticsEnabled(value),
    refresh: spaceAnalyticsProvider,
  );

  @override
  Widget build(BuildContext context) {
    final analytics = ref.watch(spaceAnalyticsProvider);
    ref.listen(spaceAnalyticsProvider, (_, next) => retireOptimistic(next));

    final enabled = shown(analytics.valueOrNull?.enabled, false);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSectionCard(
          topGap: kSettingsFirstCardGap,
          children: [
            SettingsToggleRow(
              label: 'Record analytics',
              semanticLabel: 'Record analytics',
              description:
                  'Counts messages and server memory use, never per-member activity.',
              value: enabled,
              // With no answer yet there is nothing to flip, so "on" is never guessed.
              onChanged: saving || analytics.isLoading || !analytics.hasValue
                  ? null
                  : _setEnabled,
            ),
          ],
        ),
        SettingsSaveFeedback(
          tick: successTick,
          error: actionError,
          onDismissError: clearActionError,
        ),
        // With no stats held to keep on screen, the error stands alone rather than beside an off-state preview.
        if (analytics.hasError &&
            (!enabled || analytics.valueOrNull?.stats == null))
          Padding(
            padding: const EdgeInsets.only(top: kSettingsSectionTopGap),
            child: AppErrorState(
              message: 'Could not load analytics.',
              onRetry: () => ref.invalidate(spaceAnalyticsProvider),
            ),
          )
        else if (!enabled)
          const AnalyticsGhostPreview()
        else
          AppAsyncView<api.SpaceAnalytics>(
            // A failed retry keeps the stats on screen; see AppAsyncView's own doc.
            value: AppAsyncState(
              data: analytics.valueOrNull,
              error: analytics.error,
            ),
            fromTop: kSettingsSectionTopGap,
            errorMessage: 'Could not load analytics.',
            onRetry: () => ref.invalidate(spaceAnalyticsProvider),
            data: (context, value) => value.stats == null
                ? const AnalyticsGhostPreview()
                : _StatsView(stats: value.stats!),
          ),
      ],
    );
  }
}

class _StatsView extends StatelessWidget {
  const _StatsView({required this.stats});

  final api.AnalyticsStats stats;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _OverviewCard(stats: stats),
      MessagesByDayCard(stats: stats),
      ActiveHoursCard(stats: stats),
    ],
  );
}

class _OverviewCard extends StatelessWidget {
  const _OverviewCard({required this.stats});

  final api.AnalyticsStats stats;

  @override
  Widget build(BuildContext context) => SettingsSectionCard(
    children: [
      SettingsMeterRow(
        label: 'Total messages',
        value: '${stats.totalMessages}',
      ),
      SettingsMeterRow(label: 'Members', value: '${stats.memberCount}'),
      SettingsMeterRow(label: 'Channels', value: '${stats.channelCount}'),
      SettingsMeterRow(
        label: 'Attachments stored',
        value: formatByteSize(stats.attachmentBytes),
      ),
    ],
  );
}
