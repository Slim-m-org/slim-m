// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The composer's own entry point into `composer_picker_panel.dart`: one
/// smile button that toggles a floating panel anchored above it and
/// right-aligned, the same anchored-overlay shape `emoji_picker.dart`'s
/// `EmojiPickerButton` uses for the reaction picker below a message. The
/// panel's own tab strip carries the emoji or GIF choice (GIF only when this
/// deployment has search enabled).
///
/// Desktop-only: `composer_action_bar.dart` renders this at
/// `kCompactWidth` and above and falls back to the existing bottom sheets
/// below it, where the OS keyboard is still the better answer for native
/// emoji - desktop-vs-mobile.md rule 3 ("info about a thing plus its
/// actions" -> an anchored popover on a pointer, a bottom sheet on touch).
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/animated_menu_portal.dart';
import 'composer_gif_command.dart';
import 'composer_picker_layout.dart';
import 'composer_picker_panel.dart';
import '../../../widgets/message_context_menu_layout.dart'
    show menuScreenMargin;

class ComposerPickerButton extends StatefulWidget {
  const ComposerPickerButton({
    super.key,
    required this.gifSearchEnabled,
    required this.onSelectEmoji,
    required this.onPickedGif,
    this.channelId,
    this.controller,
  });

  final String? channelId;

  /// Opens this panel on its GIF tab, for `/gif`.
  final ComposerPickerController? controller;

  final bool gifSearchEnabled;
  final ValueChanged<String> onSelectEmoji;
  final ValueChanged<api.Attachment> onPickedGif;

  @override
  State<ComposerPickerButton> createState() => _ComposerPickerButtonState();
}

class _ComposerPickerButtonState extends State<ComposerPickerButton> {
  final _controller = AnimatedMenuController();
  Offset _anchor = Offset.zero;
  ComposerPickerTab _tab = ComposerPickerTab.emoji;
  String _gifQuery = '';

  @override
  void initState() {
    super.initState();
    widget.controller?.addListener(_openGif);
  }

  @override
  void didUpdateWidget(ComposerPickerButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?.removeListener(_openGif);
      widget.controller?.addListener(_openGif);
    }
  }

  @override
  void dispose() {
    widget.controller?.removeListener(_openGif);
    super.dispose();
  }

  void _openGif() {
    final query = widget.controller?.takeGifQuery();
    if (query == null || !widget.gifSearchEnabled) return;
    if (_controller.isShowing) _controller.hide();
    setState(() {
      _anchor = _anchorOffset();
      _tab = ComposerPickerTab.gif;
      _gifQuery = query;
    });
    _show();
  }

  /// Closes the panel if it is open, otherwise opens it above this button.
  void _toggle() {
    if (_controller.isShowing) {
      _controller.hide();
      return;
    }
    setState(() {
      _anchor = _anchorOffset();
      _tab = ComposerPickerTab.emoji;
      _gifQuery = '';
    });
    _show();
  }

  void _show() {
    // Not a route, so no observer lets go of the field its search takes focus from.
    dropFocusFromHiddenKeyboard(context);
    _controller.show();
  }

  void _close() => _controller.hide();

  // A menu opened from inside the panel shares this group, so its taps are not outside the panel.
  final _tapGroup = Object();

  /// This widget's own top-right corner, in the overlay's coordinate space:
  /// [ComposerPickerLayout] lands the panel's bottom-right there, its own
  /// gap above it.
  Offset _anchorOffset() {
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    final box = context.findRenderObject() as RenderBox?;
    if (overlay == null || box == null) return Offset.zero;
    return box.localToGlobal(Offset(box.size.width, 0), ancestor: overlay);
  }

  void _selectEmoji(String emoji) {
    _close();
    widget.onSelectEmoji(emoji);
  }

  void _pickedGif(api.Attachment attachment) {
    _close();
    widget.onPickedGif(attachment);
  }

  @override
  Widget build(BuildContext context) {
    return AppOverlayPortal(
      controller: _controller.portal,
      overlayChildBuilder: (context) => Positioned.fill(
        child: CustomSingleChildLayout(
          delegate: ComposerPickerLayout(
            anchor: _anchor,
            padding:
                MediaQuery.paddingOf(context) +
                const EdgeInsets.all(menuScreenMargin),
          ),
          child: AnimatedMenuSurface(
            controller: _controller,
            alignment: Alignment.bottomRight,
            child: TapRegion(
              groupId: _tapGroup,
              onTapOutside: (_) => _close(),
              child: AppMenuTapGroup(
                groupId: _tapGroup,
                child: ComposerPickerPanel(
                  key: ValueKey((_tab, _gifQuery)),
                  initialTab: _tab,
                  gifQuery: _gifQuery,
                  channelId: widget.channelId,
                  showGifTab: widget.gifSearchEnabled,
                  onSelectEmoji: _selectEmoji,
                  onPickedGif: _pickedGif,
                  onClose: _close,
                ),
              ),
            ),
          ),
        ),
      ),
      // One button, not one per tab; the tabs already carry that choice.
      child: AppIconButton(
        icon: AppIcons.smile,
        semanticLabel: widget.gifSearchEnabled
            ? 'Insert emoji or a GIF'
            : 'Insert emoji',
        tooltip: widget.gifSearchEnabled
            ? 'Insert emoji or a GIF'
            : 'Insert emoji',
        onPressed: _toggle,
      ),
    );
  }
}
