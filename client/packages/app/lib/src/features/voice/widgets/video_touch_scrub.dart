// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Keeps a finger or pen that is only scrolling a list from seeking the video.
///
/// Material's [Slider] reports a value on tap down, before it is known whether
/// the finger will tap, drag along the bar or carry on up the page. Off a mouse
/// this holds that value back until the gesture is a tap or a sideways drag.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/foundation.dart' show ValueChanged, VoidCallback;

class TouchScrubGate {
  TouchScrubGate({
    required this.seek,
    required this.onHold,
    required this.onDiscard,
    required this.slop,
  });

  /// Commits a position to the player.
  final ValueChanged<double> seek;

  /// A value is held back; the thumb may show it.
  final ValueChanged<double> onHold;

  /// A held value was thrown away because the finger scrolled.
  final VoidCallback onDiscard;

  /// The device's touch slop, read as each gesture runs; the list scrolls past it.
  final double Function() slop;

  bool _down = false;
  // A list scrolls with a pen as it does with a finger.
  bool _scrolls = false;
  bool _horizontal = false;
  bool _scrolled = false;
  Offset _start = Offset.zero;
  double? _held;

  void pointerDown(PointerDownEvent event) {
    _down = true;
    _scrolls = event.kind != PointerDeviceKind.mouse;
    _horizontal = false;
    _scrolled = false;
    _held = null;
    _start = event.position;
  }

  void pointerMove(PointerMoveEvent event) {
    if (!_scrolls || _horizontal || _scrolled) return;
    final moved = event.position - _start;
    final slop = this.slop();
    if (moved.dx.abs() > slop && moved.dx.abs() >= moved.dy.abs()) {
      _horizontal = true;
      _commitHeld();
    } else if (moved.dy.abs() > slop) {
      _scrolled = true;
      _discardHeld();
    }
  }

  void pointerUp(PointerUpEvent event) {
    _down = false;
    if (_scrolls && !_scrolled) _commitHeld();
  }

  void pointerCancel(PointerCancelEvent event) {
    _down = false;
    _discardHeld();
  }

  /// Whether the slider's [value] was taken here and must not be sought now.
  bool hold(double value) {
    if (!_scrolls || !_down) return false;
    if (_scrolled || _horizontal) return false;
    _held = value;
    onHold(value);
    return true;
  }

  void _commitHeld() {
    final value = _held;
    _held = null;
    if (value != null) seek(value);
  }

  void _discardHeld() {
    if (_held == null) return;
    _held = null;
    onDiscard();
  }
}
