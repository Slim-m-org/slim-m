// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A file's own save button says where its download is, so nothing under the
/// file has to: the download glyph, a ring while it runs, a check once saved.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import 'downloads_controller.dart';

typedef FileSave = ({bool running, double? fraction, bool saved});

const FileSave kFileNotSaving = (running: false, fraction: null, saved: false);

FileSave watchFileSave(WidgetRef ref, String attachmentId) => ref.watch(
  downloadsProvider.select((tasks) {
    final task = tasks
        .where(
          (t) =>
              t.attachment.id == attachmentId &&
              t.phase != DownloadPhase.failed,
        )
        .firstOrNull;
    if (task == null) return kFileNotSaving;
    if (!task.running) return (running: false, fraction: null, saved: true);
    final total = task.total;
    return (
      running: true,
      fraction: total == null || total <= 0
          ? null
          : (task.received / total).clamp(0.0, 1.0),
      saved: false,
    );
  }),
);

/// The ring a running save is drawn as, in the download glyph's own box.
class DownloadRing extends StatelessWidget {
  const DownloadRing({super.key, required this.fraction});

  final double? fraction;

  @override
  Widget build(BuildContext context) {
    final fraction = this.fraction;
    if (fraction == null) return const AppSpinner(size: AppSpinnerSize.sm);
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return SizedBox.square(
      dimension: AppSizes.icon16,
      child: CircularProgressIndicator(
        value: fraction,
        strokeWidth: 2,
        color: tokens.accentFill,
        backgroundColor: tokens.borderSubtle,
        semanticsLabel: 'Downloading',
      ),
    );
  }
}
