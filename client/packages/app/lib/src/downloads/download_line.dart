// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One download's line in the card: the name, then how far it is with a way
/// to stop it, or `Saved` with the ways to reach the file.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../widgets/fitted_file_name.dart';
import '../widgets/transfer_meter.dart';
import 'download_open.dart';
import 'downloads_controller.dart';

class DownloadLine extends StatelessWidget {
  const DownloadLine({super.key, required this.task});

  final DownloadTask task;

  @override
  Widget build(BuildContext context) =>
      task.running ? _Running(task: task) : _Done(task: task);
}

class _Name extends StatelessWidget {
  const _Name(this.task);

  final DownloadTask task;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return FittedFileName(
      task.name,
      style: AppText.ui.copyWith(color: tokens.textPrimary),
    );
  }
}

class _LineButton extends StatelessWidget {
  const _LineButton({
    required this.icon,
    required this.label,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => AppIconButton(
    icon: icon,
    semanticLabel: label,
    tooltip: tooltip,
    size: AppIconButtonSize.sm,
    iconSize: AppSizes.icon16,
    onPressed: onPressed,
  );
}

class _Running extends ConsumerWidget {
  const _Running({required this.task});

  final DownloadTask task;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final total = task.total;
    final fraction = total == null || total <= 0
        ? null
        : (task.received / total).clamp(0.0, 1.0);
    final name = task.name;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          spacing: AppSpacing.s8,
          children: [
            Expanded(child: _Name(task)),
            // Speed and time left are on hover, to keep the name its room.
            Tooltip(
              message: formatDownloadLine(
                received: task.received,
                total: total,
                meter: task.meter,
              ),
              child: Text(
                formatDownloadLine(
                  received: task.received,
                  total: total,
                  meter: null,
                ),
                style: AppText.caption.copyWith(color: tokens.textSecondary),
              ),
            ),
            _LineButton(
              icon: AppIcons.dismiss,
              label: 'Cancel download of $name',
              tooltip: 'Cancel download',
              onPressed: () =>
                  ref.read(downloadsProvider.notifier).cancel(task.id),
            ),
          ],
        ),
        LinearProgressIndicator(
          value: fraction,
          minHeight: 2,
          semanticsLabel: 'Downloading $name',
          semanticsValue: fraction == null
              ? null
              : '${(fraction * 100).floor()}%',
        ),
      ],
    );
  }
}

/// Leaves by itself after [downloadDoneLingerProvider], but not while the pointer or focus is on it.
class _Done extends ConsumerStatefulWidget {
  const _Done({required this.task});

  final DownloadTask task;

  @override
  ConsumerState<_Done> createState() => _DoneState();
}

class _DoneState extends ConsumerState<_Done> {
  Timer? _expiry;
  bool _hovered = false;
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    _arm();
  }

  void _arm() {
    _expiry?.cancel();
    if (_hovered || _focused) return;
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
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final path = task.savedPath;
    final launcher = ref.watch(savedFileLauncherProvider);
    return MouseRegion(
      onEnter: (_) {
        _hovered = true;
        _arm();
      },
      onExit: (_) {
        _hovered = false;
        _arm();
      },
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onFocusChange: (focused) {
          _focused = focused;
          _arm();
        },
        child: Row(
          children: [
            Icon(AppIcons.check, size: AppSizes.icon16, color: tokens.accent),
            const SizedBox(width: AppSpacing.s8),
            Expanded(child: _Name(task)),
            const SizedBox(width: AppSpacing.s8),
            Semantics(
              liveRegion: true,
              container: true,
              label: 'Saved ${task.name}',
              child: ExcludeSemantics(
                child: Text(
                  'Saved',
                  style: AppText.caption.copyWith(color: tokens.textSecondary),
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.s4),
            if (path != null && safeToOpenSaved(path))
              _LineButton(
                icon: AppIcons.externalLink,
                label: 'Open ${task.name}',
                tooltip: 'Open',
                onPressed: () => openSavedFile(launcher, path),
              ),
            if (path != null)
              _LineButton(
                icon: AppIcons.showInFolder,
                label: 'Show ${task.name} in folder',
                tooltip: 'Show in folder',
                onPressed: () => showSavedFolder(launcher, path),
              ),
            _LineButton(
              icon: AppIcons.dismiss,
              label: 'Dismiss',
              tooltip: 'Dismiss',
              onPressed: () =>
                  ref.read(downloadsProvider.notifier).dismiss(task.id),
            ),
          ],
        ),
      ),
    );
  }
}
