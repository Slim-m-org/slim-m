// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The uplink test on the Calls page: measure what the server can send and read
/// it as screen-share advice.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../../format.dart';
import '../../../../widgets/load_error_block.dart';
import '../../../../widgets/run_guarded.dart';
import '../../providers/display_preferences.dart';
import '../../providers/uplink_recommendation.dart';
import '../../providers/uplink_test_providers.dart';
import '../../widgets/settings_detail_row.dart';
import '../../widgets/settings_hairline.dart';
import '../../widgets/settings_result_inset.dart';
import '../../widgets/settings_save_feedback.dart';
import '../../widgets/settings_section_header.dart';

class UplinkTestRows extends ConsumerStatefulWidget {
  const UplinkTestRows({super.key});

  @override
  ConsumerState<UplinkTestRows> createState() => _UplinkTestRowsState();
}

class _UplinkTestRowsState extends ConsumerState<UplinkTestRows>
    with GuardedActionState<UplinkTestRows> {
  Future<void> _run() => guard(
    whatFailed: 'measure the uplink',
    action: ref.read(uplinkRunProvider.notifier).start,
  );

  @override
  Widget build(BuildContext context) {
    final tests = ref.watch(uplinkTestsProvider);
    final isRunning = ref.watch(uplinkRunProvider);
    final results = tests.valueOrNull ?? const <api.UplinkTest>[];
    final use24Hour = watchUse24Hour(ref, context);
    return SettingsRowGroup(
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            SettingsDetailRow(
              title: 'Test uplink',
              detail: results.isEmpty
                  ? 'Uploads about 40 MB, never during a call.'
                  : '${_result(results.first, use24Hour)}. Uploads about 40 MB.',
              trailing: AppButton(
                key: const Key('uplink-test-run'),
                size: AppButtonSize.sm,
                label: isRunning
                    ? 'Testing'
                    : results.isEmpty
                    ? 'Run'
                    : 'Run again',
                onPressed: isRunning ? null : _run,
              ),
            ),
            SettingsSaveFeedback(
              tick: successTick,
              error: actionError,
              onDismissError: clearActionError,
              inCard: true,
            ),
          ],
        ),
        if (tests.hasError && results.isEmpty)
          LoadErrorBlock(
            message: 'Could not load the results.',
            onRetry: () => ref.invalidate(uplinkTestsProvider),
          ),
        if (results.isNotEmpty) _advice(results.first.mbitPerSecond),
        if (results.length > 1)
          _Lines([
            'Earlier',
            for (final test in results.skip(1)) _result(test, use24Hour),
          ]),
      ],
    );
  }

  String _result(api.UplinkTest test, bool use24Hour) {
    final when = formatDateTime(
      test.measuredAt.millisecondsSinceEpoch,
      use24Hour: use24Hour,
    );
    return '${formatMbit(test.mbitPerSecond)}, $when';
  }

  Widget _advice(double rate) => _Lines([
    'Suggested screen share quality: ${suggestedCeiling(rate).label}.',
    for (final tier in uplinkAdviceTiers)
      '${tier.id}: ${formatViewers(viewersServed(rate, tier))}',
    'Counts every viewer of every share.',
  ]);
}

class _Lines extends StatelessWidget {
  const _Lines(this.lines);

  final List<String> lines;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return SettingsResultInset(
      indent: SettingsSubRow.indent,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: AppSpacing.s4,
        children: [
          for (final line in lines)
            Text(
              line,
              style: AppText.caption.copyWith(color: tokens.textSecondary),
            ),
        ],
      ),
    );
  }
}
