// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The composer's outer frame: the gutter around the fields and the footer
/// under them, which runs the full width while a keyboard-space panel is open.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show Attachment;
import 'package:slimm_design_system/design_system.dart' show AppHaptics;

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
            child: _PanelSwipeZone(
              onClose: panelOpen
                  ? () => closeComposerPanel(ref, channelId)
                  : null,
              child: fields,
            ),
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

/// A swipe down on the message box closes the open panel, so a photo grid
/// scrolled away from its top still has a wide place to swipe.
class _PanelSwipeZone extends StatefulWidget {
  const _PanelSwipeZone({required this.onClose, required this.child});

  /// Null while no panel is open; the fields keep their place in the tree either way.
  final VoidCallback? onClose;
  final Widget child;

  @override
  State<_PanelSwipeZone> createState() => _PanelSwipeZoneState();
}

class _PanelSwipeZoneState extends State<_PanelSwipeZone> {
  static const double _distance = 40;
  static const double _velocity = 500;

  double _pulled = 0;

  void _end(DragEndDetails details) {
    if (_pulled < _distance && (details.primaryVelocity ?? 0) < _velocity) {
      return;
    }
    AppHaptics.selection();
    widget.onClose?.call();
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onClose != null;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      excludeFromSemantics: true,
      onVerticalDragStart: enabled ? (_) => _pulled = 0 : null,
      onVerticalDragUpdate: enabled ? (d) => _pulled += d.delta.dy : null,
      onVerticalDragEnd: enabled ? _end : null,
      child: widget.child,
    );
  }
}
