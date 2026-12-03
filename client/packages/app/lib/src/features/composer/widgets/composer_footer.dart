// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What sits under the composer's action bar: the length counter, then the phone's keyboard-space panel.
library;

import 'package:flutter/material.dart';

import 'staged_attachment_model.dart';
import 'composer_extras.dart';
import 'package:slimm_api/api.dart' show Attachment;

import '../../../routing/breakpoints.dart' show paneGutterOf;
import 'composer_panel_dock.dart';

class ComposerFooter extends StatelessWidget {
  const ComposerFooter({
    required this.channelId,
    required this.charCount,
    required this.stageFile,
    required this.onBrowse,
    required this.showGifTab,
    required this.onSelectEmoji,
    required this.onPickedGif,
    super.key,
  });

  final String channelId;
  final int charCount;
  final Future<void> Function(FileSource file) stageFile;
  final VoidCallback onBrowse;
  final bool showGifTab;
  final ValueChanged<String> onSelectEmoji;
  final ValueChanged<Attachment> onPickedGif;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: EdgeInsets.fromLTRB(
          paneGutterOf(context) + 4,
          4,
          paneGutterOf(context) + 4,
          0,
        ),
        child: Align(
          alignment: Alignment.centerLeft,
          child: MessageLengthCounter(length: charCount),
        ),
      ),
      ComposerPanelDock(
        channelId: channelId,
        stageFile: stageFile,
        onBrowse: onBrowse,
        showGifTab: showGifTab,
        onSelectEmoji: onSelectEmoji,
        onPickedGif: onPickedGif,
      ),
    ],
  );
}
