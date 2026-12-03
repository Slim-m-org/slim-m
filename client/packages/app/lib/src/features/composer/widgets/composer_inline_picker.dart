// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The emoji and GIF pickers as a phone panel in the keyboard's space.
///
/// Rule 3 of `docs/design/desktop-vs-mobile.md` puts an anchored popover on a
/// pointer and something at the bottom of the screen on touch; this is the
/// bottom-of-the-screen half, docked under the composer like the photo strip
/// so the thread stays visible and the composer does not move. The tabs and
/// bodies are the ones the pointer popover shows, from `composer_picker_panel.dart`.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;

import '../../emoji/widgets/emoji_picker_sheets.dart' show SpaceEmojiSheetBody;
import '../providers/composer_panel.dart';
import 'composer_panel_frame.dart';
import 'composer_picker_panel.dart' show ComposerPickerTab, composerPickerBody;

class ComposerInlinePicker extends StatefulWidget {
  const ComposerInlinePicker({
    super.key,
    required this.request,
    required this.height,
    required this.showGifTab,
    required this.onSelectEmoji,
    required this.onPickedGif,
    required this.onClose,
    this.channelId,
  });

  final ComposerPanelRequest request;
  final double height;
  final bool showGifTab;
  final String? channelId;
  final ValueChanged<String> onSelectEmoji;
  final ValueChanged<api.Attachment> onPickedGif;
  final VoidCallback onClose;

  @override
  State<ComposerInlinePicker> createState() => _ComposerInlinePickerState();
}

class _ComposerInlinePickerState extends State<ComposerInlinePicker> {
  late ComposerPickerTab _tab =
      widget.request.panel == ComposerPanel.gif && widget.showGifTab
      ? ComposerPickerTab.gif
      : ComposerPickerTab.emoji;

  @override
  Widget build(BuildContext context) {
    return ComposerPanelFrame(
      height: widget.height,
      closeLabel: 'Close emoji and GIF picker',
      onClose: widget.onClose,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: composerPickerBody(
          tab: _tab,
          onSelectTab: (i) =>
              setState(() => _tab = ComposerPickerTab.values[i]),
          showGifTab: widget.showGifTab,
          // Space list only: a phone's keyboard already has every native emoji.
          emojiBody: SpaceEmojiSheetBody(onSelect: widget.onSelectEmoji),
          onPickedGif: widget.onPickedGif,
          focusGifSearch: widget.request.focusesSearch,
          fillHeight: true,
          channelId: widget.channelId,
          gifQuery: widget.request.gifQuery,
        ),
      ),
    );
  }
}
