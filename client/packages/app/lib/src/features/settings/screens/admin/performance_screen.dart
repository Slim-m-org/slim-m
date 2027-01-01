// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Messages and files page: how long messages stay, what may be uploaded
/// and what one canvas may hold. Needs MANAGE_SERVER.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../format.dart';
import '../../../../providers/admin_providers.dart';
import '../../widgets/settings_disclosure.dart';
import '../../widgets/settings_section_header.dart';
import 'canvas_cap_row.dart';
import 'keep_messages_row.dart';
import 'largest_file_row.dart';
import 'link_previews_row.dart';
import 'photo_rows.dart';

export 'keep_messages_row.dart'
    show retentionConfirmMessage, retentionCutoff, retentionDeletesHistory;

/// On the folded row, for a test or a snapshot to open it by.
const canvasFoldKey = Key('canvas-fold');

class PerformancePane extends StatelessWidget {
  const PerformancePane({super.key});

  @override
  Widget build(BuildContext context) => const Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SettingsSectionCard(
        title: 'Messages',
        children: [KeepMessagesRow(), LinkPreviewsRow()],
      ),
      SettingsSectionCard(
        title: 'Files',
        children: [LargestFileRow(), PhotoRows()],
      ),
      _CanvasCard(),
    ],
  );
}

class _CanvasCard extends ConsumerWidget {
  const _CanvasCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cap = ref.watch(spaceCanvasCapProvider).valueOrNull;
    return SettingsSectionCard(
      children: [
        SettingsDisclosure(
          title: 'Canvas',
          toggleKey: canvasFoldKey,
          searchLabels: const {CanvasCapRow.label},
          summary: cap == null ? '' : '${formatCount(cap)} objects',
          children: const [CanvasCapRow()],
        ),
      ],
    );
  }
}
