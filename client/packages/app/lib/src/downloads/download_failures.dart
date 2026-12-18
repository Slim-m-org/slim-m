// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Where a download that went wrong stays visible, wherever the user navigates.
///
/// Running and saved downloads show here too, so one can be found, stopped or
/// opened from any channel; a failure stays until dismissed. The card floats
/// over the shell's bottom edge and never moves the content around it.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import 'download_status_row.dart';
import 'downloads_controller.dart';

/// The widest a failure card grows, so it reads as a card rather than a bar.
const double _maxWidth = 420;

class DownloadFailureHost extends ConsumerWidget {
  const DownloadFailureHost({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tasks = ref.watch(downloadsProvider);
    final failed = [
      for (final t in tasks)
        if (t.phase == DownloadPhase.failed) t,
    ];
    final active = [
      for (final t in tasks)
        if (t.phase != DownloadPhase.failed) t,
    ];
    final downloads = ref.read(downloadsProvider.notifier);
    return Stack(
      children: [
        Positioned.fill(child: child),
        if (tasks.isNotEmpty)
          Positioned(
            left: AppSpacing.s16,
            right: AppSpacing.s16,
            bottom: AppSpacing.s16,
            // Above every Scaffold, so it brings the Material its text styles from.
            child: Material(
              type: MaterialType.transparency,
              child: SafeArea(
                top: false,
                child: Align(
                  alignment: Alignment.bottomLeft,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: _maxWidth),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      spacing: AppSpacing.s8,
                      children: [
                        if (active.isNotEmpty)
                          _ActiveCard(
                            children: [
                              for (final task in active)
                                DownloadStatusRow(
                                  key: ValueKey('download-${task.id}'),
                                  task: task,
                                ),
                            ],
                          ),
                        for (final task in failed)
                          AppErrorState(
                            message:
                                task.message ??
                                'Could not save ${task.attachment.filename}.',
                            onRetry: () => downloads.retry(task.id),
                            onDismiss: () => downloads.dismiss(task.id),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _ActiveCard extends StatelessWidget {
  const _ActiveCard({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpacing.s12),
      decoration: BoxDecoration(
        color: tokens.surfaceRaised,
        border: Border.all(color: tokens.borderSubtle),
        borderRadius: BorderRadius.circular(AppRadii.control),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: AppSpacing.s8,
        children: children,
      ),
    );
  }
}
