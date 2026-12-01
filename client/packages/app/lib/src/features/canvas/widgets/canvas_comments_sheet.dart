// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Opens an object's comment thread: a sheet on a phone, a dialog on a desktop (desktop-vs-mobile rule 3).
library;

import 'package:flutter/widgets.dart';
import 'package:slimm_design_system/design_system.dart';

import 'canvas_comments_panel.dart';

Future<void> showCanvasComments(
  BuildContext context, {
  required String channelId,
  required String objectId,
  required bool canWrite,
  required bool canModerate,
}) => showAppSheet<void>(
  context,
  semanticLabel: 'Comments',
  builder: (_) => Padding(
    padding: const EdgeInsets.fromLTRB(
      AppSpacing.s16,
      kSheetDialogTopInset,
      AppSpacing.s16,
      AppSpacing.s16,
    ),
    child: CanvasCommentsPanel(
      channelId: channelId,
      objectId: objectId,
      canWrite: canWrite,
      canModerate: canModerate,
    ),
  ),
);
