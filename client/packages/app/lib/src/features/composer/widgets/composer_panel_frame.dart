// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The chrome every keyboard-space panel shares: a sunken card that reaches
/// the screen's bottom edge, topped by a grab handle that closes it on a tap
/// or a swipe down.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import 'photo_strip_tiles.dart' show PhotoStripGrabHandle;

/// The gap between the composer and a panel, where its bottom padding sits with no panel open.
const double composerPanelGap = AppSpacing.s8;

/// How far, or how fast, a downward drag must go to close the panel.
const double _closeDistance = 80;
const double _closeVelocity = 700;

/// Lets a scrollable inside the panel hand its overscroll to the panel's own swipe-down.
class ComposerPanelDrag extends InheritedWidget {
  const ComposerPanelDrag({
    super.key,
    required this.dragBy,
    required this.dragEnd,
    required this.dragging,
    required super.child,
  });

  final void Function(double dy) dragBy;
  final void Function(double velocity) dragEnd;
  final bool Function() dragging;

  static ComposerPanelDrag? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ComposerPanelDrag>();

  @override
  bool updateShouldNotify(ComposerPanelDrag oldWidget) => false;
}

class ComposerPanelFrame extends StatefulWidget {
  const ComposerPanelFrame({
    super.key,
    required this.height,
    required this.closeLabel,
    required this.onClose,
    required this.child,
  });

  /// The card's height below its gap, home-indicator strip included.
  final double height;
  final String closeLabel;
  final VoidCallback onClose;
  final Widget child;

  /// The frame itself, so a test can read where the panel ends.
  static const frameKey = Key('composer-panel-frame');

  @override
  State<ComposerPanelFrame> createState() => _ComposerPanelFrameState();
}

class _ComposerPanelFrameState extends State<ComposerPanelFrame>
    with SingleTickerProviderStateMixin {
  /// How far a swipe-down has pulled the panel.
  double _drag = 0;

  /// Springs a short pull back to rest.
  late final AnimationController _settle =
      AnimationController(vsync: this, duration: AppMotion.base)..addListener(
        () => setState(() => _drag = _settleFrom * (1 - _settle.value)),
      );
  double _settleFrom = 0;

  @override
  void dispose() {
    _settle.dispose();
    super.dispose();
  }

  void _dragBy(double dy) {
    _settle.stop();
    setState(() => _drag = (_drag + dy).clamp(0, double.infinity));
  }

  void _dragEnd(double velocity) {
    if (_drag >= _closeDistance || velocity >= _closeVelocity) {
      AppHaptics.selection();
      widget.onClose();
      return;
    }
    _settleFrom = _drag;
    unawaited(_settle.forward(from: 0));
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    // The panel runs to the screen edge, so the home indicator's strip is part of it rather than empty space under it.
    final edge = MediaQuery.viewPaddingOf(context).bottom;
    return ComposerPanelDrag(
      dragBy: _dragBy,
      dragEnd: _dragEnd,
      dragging: () => _drag > 0,
      child: Padding(
        padding: const EdgeInsets.only(top: composerPanelGap),
        child: Transform.translate(
          offset: Offset(0, _drag),
          child: Container(
            key: ComposerPanelFrame.frameKey,
            height: widget.height,
            decoration: BoxDecoration(
              color: tokens.surfaceSunken,
              borderRadius: edge > 0
                  ? const BorderRadius.vertical(
                      top: Radius.circular(AppRadii.card),
                    )
                  : BorderRadius.circular(AppRadii.card),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(
                  button: true,
                  label: widget.closeLabel,
                  onTap: widget.onClose,
                  excludeSemantics: true,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: widget.onClose,
                    onVerticalDragUpdate: (d) => _dragBy(d.delta.dy),
                    onVerticalDragEnd: (d) => _dragEnd(d.primaryVelocity ?? 0),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: AppSpacing.s8,
                      ),
                      child: Center(
                        child: PhotoStripGrabHandle(color: tokens.borderStrong),
                      ),
                    ),
                  ),
                ),
                Expanded(child: widget.child),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
