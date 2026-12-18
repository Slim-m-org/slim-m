// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The emoji and GIF pickers as a phone panel in the keyboard's space.
///
/// Rule 3 of `docs/design/desktop-vs-mobile.md` puts an anchored popover on a
/// pointer and something at the bottom of the screen on touch; this is the
/// bottom-of-the-screen half, docked under the composer like the photo strip
/// so the thread stays visible and the composer does not move. The bodies are
/// the ones the pointer popover shows; here each folds its search and the
/// Emoji/GIF switch into one top row, which is also the swipe-down zone.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;

import '../../emoji/widgets/emoji_picker_sheets.dart' show SpaceEmojiSheetBody;
import '../providers/composer_panel.dart';
import 'composer_panel_frame.dart';
import 'composer_picker_panel.dart' show ComposerPickerTab, WarmTrendingGifs;
import 'composer_picker_switch.dart';
import 'gif_picker.dart' show GifPickerBody;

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

  void _select(ComposerPickerTab tab) => setState(() => _tab = tab);

  @override
  Widget build(BuildContext context) {
    final switcher = widget.showGifTab
        ? ComposerPickerSwitch(tab: _tab, onSelect: _select)
        : null;
    Widget topRow(Widget row) => ComposerPanelTopRow(child: row);
    return ComposerPanelFrame(
      height: widget.height,
      closeLabel: 'Close emoji and GIF picker',
      onClose: widget.onClose,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.showGifTab) WarmTrendingGifs(channelId: widget.channelId),
          Expanded(
            child: ComposerPanelScrollHandoff(
              child: switch (_tab) {
                // Space list only: a phone's keyboard already has every native emoji.
                ComposerPickerTab.emoji => SpaceEmojiSheetBody(
                  compact: true,
                  trailing: switcher,
                  rowWrapper: topRow,
                  onSelect: widget.onSelectEmoji,
                ),
                ComposerPickerTab.gif => GifPickerBody(
                  compact: true,
                  fill: true,
                  trailing: switcher,
                  rowWrapper: topRow,
                  channelId: widget.channelId,
                  onPicked: widget.onPickedGif,
                  initialQuery: widget.request.gifQuery,
                  focusSearch: widget.request.focusesSearch,
                ),
              },
            ),
          ),
        ],
      ),
    );
  }
}
