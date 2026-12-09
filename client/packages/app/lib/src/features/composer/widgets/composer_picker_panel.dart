// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The composer's own Emoji/GIFs picker: `composer_emoji_browse.dart`'s
/// `ComposerEmojiPicker` under an Emoji tab, `gif_picker.dart`'s
/// `GifPickerBody` under a GIFs tab, both inside one floating card.
/// `composer_picker_button.dart` anchors and opens this.
///
/// The Emoji tab is deliberately its own richer view rather than the shared
/// `EmojiPickerPanel` the hover-anchored reaction picker uses - see
/// `composer_emoji_browse.dart`'s own doc comment for why, and the PR body
/// for the blast-radius reasoning.
///
/// Stickers are deliberately absent. Nothing in this repo models a sticker -
/// no server type, no schema entry, no client model - so there is no tab for
/// one to hide behind. The configured GIF provider happens to expose a
/// stickers endpoint too, but adding a whole new media kind is a product
/// decision for the owner, not something to slip in alongside this fix.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/platform.dart';

import 'composer_emoji_browse.dart';
import 'composer_picker_switch.dart';
import '../../emoji/widgets/emoji_picker_panel.dart' show pickerWidth;
import 'gif_picker.dart' show GifPickerBody;
import '../providers/gif_preview_bytes.dart';
import '../providers/gif_trending.dart';

/// Which half of the panel is showing.
enum ComposerPickerTab { emoji, gif }

class ComposerPickerPanel extends StatefulWidget {
  const ComposerPickerPanel({
    super.key,
    required this.initialTab,
    required this.onSelectEmoji,
    required this.onPickedGif,
    required this.onClose,
    this.showGifTab = true,
    this.width = pickerWidth,
    this.gifQuery = '',
    this.channelId,
  });

  final ComposerPickerTab initialTab;

  /// The channel a picked GIF is headed for, so its overwrites decide who may browse.
  final String? channelId;

  /// What the GIF tab searches for when it opens.
  final String gifQuery;
  final ValueChanged<String> onSelectEmoji;
  final ValueChanged<api.Attachment> onPickedGif;
  final VoidCallback onClose;

  /// Off for a deployment with no GIF provider configured, matching the
  /// button's own `gifSearchEnabled` gate: no tab for a feature that has
  /// nowhere to reach.
  final bool showGifTab;
  final double width;

  @override
  State<ComposerPickerPanel> createState() => _ComposerPickerPanelState();
}

class _ComposerPickerPanelState extends State<ComposerPickerPanel> {
  late ComposerPickerTab _tab = widget.initialTab;

  // An overlay is not a route, so without its own closed-loop scope Tab walks out into the transcript behind.
  final _scope = FocusScopeNode(
    debugLabel: 'composer picker',
    traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
  );

  @override
  void dispose() {
    _scope.dispose();
    super.dispose();
  }

  void _selectTab(int index) =>
      setState(() => _tab = ComposerPickerTab.values[index]);

  @override
  Widget build(BuildContext context) {
    final close = activatorFor(AppAction.escape);
    return FocusScope(
      node: _scope,
      child: FocusTraversalGroup(
        // The switch is ordered first, then the search and grid read in their own order.
        policy: OrderedTraversalPolicy(),
        child: CallbackShortcuts(
          // The emoji tab's own search/grid nav lives inside ComposerEmojiPicker.
          bindings: {if (close != null) close: widget.onClose},
          child: AppMenu(
            width: widget.width,
            children: composerPickerBody(
              tab: _tab,
              onSelectTab: _selectTab,
              showGifTab: widget.showGifTab,
              // The richer pointer view; the phone's inline panel hosts SpaceEmojiSheetBody instead.
              emojiBody: (switcher) => ComposerEmojiPicker(
                trailing: switcher,
                onSelect: widget.onSelectEmoji,
                onClose: widget.onClose,
              ),
              onPickedGif: widget.onPickedGif,
              focusGifSearch: true,
              channelId: widget.channelId,
              gifQuery: widget.gifQuery,
            ),
          ),
        ),
      ),
    );
  }
}

/// Whichever half the tab selects, each with the Emoji/GIF switch at the end of its own search row, and no card around them.
///
/// The pointer-anchored panel wraps this in [AppMenu]'s floating card; the
/// phone's keyboard-space panel lays the same row out in
/// `ComposerInlinePicker`, over the same two bodies and the same switch.
List<Widget> composerPickerBody({
  required ComposerPickerTab tab,
  required ValueChanged<int> onSelectTab,
  required bool showGifTab,
  required Widget Function(Widget? switcher) emojiBody,
  required ValueChanged<api.Attachment> onPickedGif,
  required bool focusGifSearch,
  String? channelId,
  String gifQuery = '',
}) {
  final switcher = showGifTab
      ? ComposerPickerSwitch(
          tab: tab,
          onSelect: (next) =>
              onSelectTab(ComposerPickerTab.values.indexOf(next)),
        )
      : null;
  return [
    if (showGifTab) WarmTrendingGifs(channelId: channelId),
    switch (tab) {
      ComposerPickerTab.emoji => emojiBody(switcher),
      ComposerPickerTab.gif => GifPickerBody(
        channelId: channelId,
        onPicked: onPickedGif,
        initialQuery: gifQuery,
        focusSearch: focusGifSearch,
        trailing: switcher,
      ),
    },
  ];
}

/// How many trending thumbnails to fetch before the GIFs tab opens: about one row.
const _warmThumbnails = 6;

/// Starts the trending fetch and its first thumbnails as the picker opens, so
/// switching to GIFs shows tiles at once; draws nothing.
class WarmTrendingGifs extends ConsumerStatefulWidget {
  const WarmTrendingGifs({super.key, required this.channelId});

  final String? channelId;

  @override
  ConsumerState<WarmTrendingGifs> createState() => _WarmTrendingGifsState();
}

class _WarmTrendingGifsState extends ConsumerState<WarmTrendingGifs> {
  @override
  void initState() {
    super.initState();
    _warm();
  }

  Future<void> _warm() async {
    try {
      final trending = await ref.read(
        trendingGifsProvider(widget.channelId).future,
      );
      if (!mounted) return;
      for (final gif in trending.take(_warmThumbnails)) {
        ref
            .read(
              gifPreviewBytesProvider((
                gifId: gif.id,
                channelId: widget.channelId,
              )).future,
            )
            .ignore();
      }
    } on Object catch (error, stack) {
      api.AppLog.swallowed(
        api.LogTag.ui,
        'Could not preload trending GIFs; the GIF tab shows its own error when opened',
        error,
        stack,
      );
    }
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
