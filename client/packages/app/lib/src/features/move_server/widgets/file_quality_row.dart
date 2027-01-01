// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Original or compressed files, for every copy that offers the choice.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../settings/widgets/settings_segmented_row.dart';
import '../../settings/widgets/settings_select_row.dart';
import '../providers/move_server.dart';

class FileQualityRow extends ConsumerWidget {
  const FileQualityRow({
    super.key,
    required this.optimize,
    required this.onChanged,
  });

  final bool optimize;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hasVideoTranscoder =
        ref.watch(
          discordImportProvider.select(
            (o) => o.valueOrNull?.hasVideoTranscoder,
          ),
        ) ??
        false;
    return SettingsSegmentedRow<bool>(
      label: 'File quality',
      description: !optimize
          ? 'Every file stays exactly as it was sent.'
          : hasVideoTranscoder
          ? 'Images are compressed during the import, videos afterward, '
                'and originals are discarded.'
          : 'Compresses images, not videos, and discards the originals.',
      value: optimize,
      choices: const [
        SettingsChoice(value: false, label: 'Original'),
        SettingsChoice(value: true, label: 'Compressed'),
      ],
      onChanged: onChanged,
    );
  }
}
