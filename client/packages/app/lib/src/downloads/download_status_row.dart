// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One download's live status: how much has arrived, how fast, how long is
/// left, and a way to stop it; once saved, where to find the file.
///
/// The twin of the composer's upload line, so both read the same.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../widgets/short_file_name.dart';
import '../widgets/transfer_meter.dart';
import 'download_open.dart';
import 'downloads_controller.dart';

class DownloadStatusRow extends ConsumerWidget {
  const DownloadStatusRow({
    super.key,
    required this.task,
    this.showName = true,
  });

  final DownloadTask task;

  /// False where the file's own chip already names it.
  final bool showName;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return switch (task.phase) {
      DownloadPhase.running => _Running(task: task, showName: showName),
      DownloadPhase.done => _Done(task: task, showName: showName),
      DownloadPhase.failed => const SizedBox.shrink(),
    };
  }
}

class _Name extends StatelessWidget {
  const _Name(this.task);

  final DownloadTask task;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return ShortFileName(
      task.attachment.filename,
      style: AppText.ui.copyWith(color: tokens.textPrimary),
    );
  }
}

class _Running extends ConsumerWidget {
  const _Running({required this.task, required this.showName});

  final DownloadTask task;
  final bool showName;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final total = task.total;
    final fraction = total == null || total <= 0
        ? null
        : (task.received / total).clamp(0.0, 1.0);
    final name = task.attachment.filename;
    return Row(
      children: [
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (showName) _Name(task),
              Text(
                formatDownloadLine(
                  received: task.received,
                  total: total,
                  meter: task.meter,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppText.caption.copyWith(color: tokens.textSecondary),
              ),
              const SizedBox(height: AppSpacing.s4),
              LinearProgressIndicator(
                value: fraction,
                minHeight: 3,
                semanticsLabel: 'Downloading $name',
                semanticsValue: fraction == null
                    ? null
                    : '${(fraction * 100).floor()}%',
              ),
            ],
          ),
        ),
        const SizedBox(width: AppSpacing.s8),
        AppIconButton(
          icon: AppIcons.dismiss,
          semanticLabel: 'Cancel download of $name',
          tooltip: 'Cancel download',
          size: AppIconButtonSize.sm,
          iconSize: AppSizes.icon16,
          onPressed: () => ref.read(downloadsProvider.notifier).cancel(task.id),
        ),
      ],
    );
  }
}

class _Done extends ConsumerStatefulWidget {
  const _Done({required this.task, required this.showName});

  final DownloadTask task;
  final bool showName;

  @override
  ConsumerState<_Done> createState() => _DoneState();
}

class _DoneState extends ConsumerState<_Done> {
  Timer? _expiry;

  @override
  void initState() {
    super.initState();
    final container = ProviderScope.containerOf(context, listen: false);
    _expiry = Timer(
      container.read(downloadDoneLingerProvider),
      () => container.read(downloadsProvider.notifier).dismiss(widget.task.id),
    );
  }

  @override
  void dispose() {
    _expiry?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final task = widget.task;
    final showName = widget.showName;
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final path = task.savedPath;
    final launcher = ref.watch(savedFileLauncherProvider);
    return Semantics(
      liveRegion: true,
      container: true,
      child: Row(
        children: [
          Icon(AppIcons.check, size: AppSizes.icon16, color: tokens.accent),
          const SizedBox(width: AppSpacing.s8),
          Expanded(
            child: Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: AppSpacing.s8,
              children: [
                if (showName)
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 220),
                    child: _Name(task),
                  ),
                Text(
                  'Saved',
                  style: AppText.caption.copyWith(color: tokens.textSecondary),
                ),
                if (path != null && safeToOpenSaved(path))
                  AppButton(
                    label: 'Open',
                    size: AppButtonSize.sm,
                    variant: AppButtonVariant.ghost,
                    onPressed: () => openSavedFile(launcher, path),
                  ),
                if (path != null)
                  AppButton(
                    label: 'Show in folder',
                    size: AppButtonSize.sm,
                    variant: AppButtonVariant.ghost,
                    onPressed: () => showSavedFolder(launcher, path),
                  ),
              ],
            ),
          ),
          AppIconButton(
            icon: AppIcons.dismiss,
            semanticLabel: 'Dismiss',
            tooltip: 'Dismiss',
            size: AppIconButtonSize.sm,
            iconSize: AppSizes.icon16,
            onPressed: () =>
                ref.read(downloadsProvider.notifier).dismiss(task.id),
          ),
        ],
      ),
    );
  }
}
