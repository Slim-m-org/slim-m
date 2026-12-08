// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The composer's outer frame: the gutter around the fields and the footer
/// under them, which runs the full width while a keyboard-space panel is open.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show Attachment;

import '../../../routing/breakpoints.dart' show paneGutterOf;
import '../../../widgets/bottom_edge_safe_area.dart';
import '../providers/composer_panel.dart';
import 'composer_footer.dart';
import 'staged_attachment_model.dart';

class ComposerFrame extends ConsumerWidget {
  const ComposerFrame({
    required this.channelId,
    required this.fields,
    required this.charCount,
    required this.stageFile,
    required this.onBrowse,
    required this.showGifTab,
    required this.onSelectEmoji,
    required this.onPickedGif,
    super.key,
  });

  final String channelId;
  final Widget fields;
  final int charCount;
  final Future<void> Function(FileSource file) stageFile;
  final VoidCallback onBrowse;
  final bool showGifTab;
  final ValueChanged<String> onSelectEmoji;
  final ValueChanged<Attachment> onPickedGif;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // An open panel reaches the screen edge and pads its own last row past the home indicator.
    final panelOpen = watchComposerPanelOpen(
      ref,
      channelId,
      MediaQuery.sizeOf(context).width,
    );
    final body = Padding(
      padding: EdgeInsets.only(bottom: panelOpen ? 0 : 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            // The same gutter the message rows and header use; a differently inset composer is visibly crooked.
            padding: EdgeInsets.symmetric(horizontal: paneGutterOf(context)),
            child: fields,
          ),
          // Outside the gutter, so an open panel runs the full screen width.
          ComposerFooter(
            channelId: channelId,
            charCount: charCount,
            stageFile: stageFile,
            onBrowse: onBrowse,
            showGifTab: showGifTab,
            // No focus request: the panel stays open for the next pick and the keyboard stays away.
            onSelectEmoji: onSelectEmoji,
            onPickedGif: onPickedGif,
          ),
        ],
      ),
    );
    // The padding self-cancels when the keyboard covers the home indicator.
    return BottomEdgeSafeArea(bottom: !panelOpen, child: body);
  }
}
