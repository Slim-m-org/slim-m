// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one place a download speaks: a small card in the toasts' corner with a
/// line per file, running, saved or failed. `ToastOverlay` stacks it with the
/// toasts, so neither covers the other.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import 'download_line.dart';
import 'downloads_controller.dart';

const double kDownloadCardWidth = 400;

/// About four lines; more scroll, so the card stays small.
const double kDownloadCardMaxHeight = 188;

class DownloadCard extends ConsumerWidget {
  const DownloadCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final tasks = ref.watch(downloadsProvider);
    final downloads = ref.read(downloadsProvider.notifier);
    return ConstrainedBox(
      constraints: const BoxConstraints(
        maxWidth: kDownloadCardWidth,
        maxHeight: kDownloadCardMaxHeight,
      ),
      child: Container(
        width: double.infinity,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: tokens.surfaceRaised,
          border: Border.all(color: tokens.borderSubtle),
          borderRadius: BorderRadius.circular(AppRadii.card),
          boxShadow: AppShadows.canvasTile,
        ),
        // Reversed, so the newest line is the one in view when it scrolls.
        child: SingleChildScrollView(
          reverse: true,
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.s12,
            vertical: AppSpacing.s8,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: AppSpacing.s4,
            children: [
              for (final task in tasks)
                if (task.phase == DownloadPhase.failed)
                  AppErrorState(
                    key: ValueKey('download-${task.id}'),
                    message: task.message ?? 'Could not save ${task.name}.',
                    onRetry: () => downloads.retry(task.id),
                    onDismiss: () => downloads.dismiss(task.id),
                  )
                else
                  DownloadLine(
                    key: ValueKey('download-${task.id}'),
                    task: task,
                  ),
            ],
          ),
        ),
      ),
    );
  }
}
