// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What became of a command run in this channel: a quiet line while its bot
/// is waited for, and a lasting one when it did not work.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../providers/app_command_runs.dart';

/// Above the composer, beside the typing line.
class AppCommandRunLine extends ConsumerWidget {
  const AppCommandRunLine({super.key, required this.channelId});

  final String channelId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final runs = ref.watch(
      appCommandRunsProvider.select(
        (all) => AppCommandRunsHere([
          for (final run in all.values)
            if (run.call.channelId == channelId) run,
        ]),
      ),
    );
    final failed = runs.failed;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppRevealBand(
          child: failed == null
              ? null
              : Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.s8),
                  child: _Failure(run: failed),
                ),
        ),
        AppRevealBand(
          child: switch (runs.waiting) {
            final run? => _Waiting(run: run),
            null => null,
          },
        ),
      ],
    );
  }
}

/// One channel's runs, equal while neither line changes.
@immutable
class AppCommandRunsHere {
  AppCommandRunsHere(List<AppCommandRun> runs)
    : failed = runs.where((r) => r.failure != null).lastOrNull,
      waiting = runs.where((r) => r.failure == null).lastOrNull;

  final AppCommandRun? failed;
  final AppCommandRun? waiting;

  @override
  bool operator ==(Object other) =>
      other is AppCommandRunsHere &&
      other.failed == failed &&
      other.waiting == waiting;

  @override
  int get hashCode => Object.hash(failed, waiting);
}

class _Waiting extends StatelessWidget {
  const _Waiting({required this.run});

  final AppCommandRun run;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Semantics(
      liveRegion: true,
      child: Padding(
        padding: const EdgeInsets.only(left: AppSpacing.s4, bottom: 2),
        child: Row(
          spacing: AppSpacing.s8,
          children: [
            const ExcludeSemantics(child: AppSpinner(size: AppSpinnerSize.sm)),
            Flexible(
              child: Text(
                'Waiting for ${run.call.command.botDisplayName} to answer '
                '${run.call.shownName}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppText.caption.copyWith(color: tokens.textSecondary),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Failure extends ConsumerWidget {
  const _Failure({required this.run});

  final AppCommandRun run;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final runs = ref.read(appCommandRunsProvider.notifier);
    return AppErrorState(
      message: run.failure!,
      onRetry: () => unawaited(runs.run(run.call)),
      onDismiss: () => runs.dismiss(run),
    );
  }
}
