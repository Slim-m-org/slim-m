// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The part of a shared screen that takes the pen while a tool is down.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

/// Says when it leaves the tree: a recognizer that goes mid-drag reports neither an end nor a cancel.
class ScreenAnnotateSurface extends StatefulWidget {
  const ScreenAnnotateSurface({
    super.key,
    required this.onStart,
    required this.onUpdate,
    required this.onEnd,
    required this.onGone,
    required this.onSignal,
    this.onTapUp,
  });

  final GestureDragStartCallback onStart;
  final GestureDragUpdateCallback onUpdate;
  final VoidCallback onEnd;

  /// Called from dispose, so it must not rebuild or notify anything at once.
  final VoidCallback onGone;
  final void Function(PointerSignalEvent) onSignal;
  final GestureTapUpCallback? onTapUp;

  @override
  State<ScreenAnnotateSurface> createState() => _ScreenAnnotateSurfaceState();
}

class _ScreenAnnotateSurfaceState extends State<ScreenAnnotateSurface> {
  @override
  void dispose() {
    widget.onGone();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: SystemMouseCursors.precise,
    child: Listener(
      onPointerSignal: widget.onSignal,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanStart: widget.onStart,
        onPanUpdate: widget.onUpdate,
        onPanEnd: (_) => widget.onEnd(),
        onPanCancel: widget.onEnd,
        onTapUp: widget.onTapUp,
      ),
    ),
  );
}
