// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one value of a slider that catches: its marked default.
///
/// A drag works in pointer positions. Positions within [reach] of the mark all
/// give the mark, and the ones past it are squeezed so that both ends are still
/// reached. So every value can be set, nothing depends on how fast the pointer
/// moved, and pressing the thumb where it is drawn gives the value it shows.
library;

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

class SliderDetent {
  const SliderDetent(this.at, {required this.reach});

  final double at;

  /// How far the pointer travels to each side before the value leaves [at].
  final double reach;

  double valueAt(double position, double min, double max) {
    final away = position - at;
    if (away.abs() <= reach) return at;
    final side = away > 0 ? max - at : at - min;
    return at + away.sign * (away.abs() - reach) * side / (side - reach);
  }

  double positionOf(double value, double min, double max) {
    final away = value - at;
    if (away == 0) return at;
    final side = away > 0 ? max - at : at - min;
    return at + away.sign * (reach + away.abs() * (side - reach) / side);
  }

  /// A step that would pass over [at] lands on it.
  double stepTo(double from, double to) =>
      (from - at) * (to - at) < 0 ? at : to;
}

/// Reports a double tap or double click without joining the gesture arena, so a drag underneath is never delayed.
/// Both presses must be on the thumb: two quick presses along a track set two values, and are no request for the default.
class DoubleTapWatch extends StatefulWidget {
  const DoubleTapWatch({
    super.key,
    required this.onDoubleTap,
    required this.onThumb,
    required this.child,
  });

  /// Null switches the watch off.
  final VoidCallback? onDoubleTap;

  /// Whether a press there is on the thumb as it is drawn then.
  final bool Function(Offset local) onThumb;
  final Widget child;

  @override
  State<DoubleTapWatch> createState() => _DoubleTapWatchState();
}

class _DoubleTapWatchState extends State<DoubleTapWatch> {
  Timer? _window;
  Offset? _firstTap;
  Offset? _down;
  bool _moved = false;
  bool _grabbed = false;

  void _onDown(PointerDownEvent event) {
    _down = event.position;
    _moved = false;
    _grabbed = widget.onThumb(event.localPosition);
  }

  void _onMove(PointerMoveEvent event) {
    final down = _down;
    if (down != null && (event.position - down).distance > kTouchSlop) {
      _moved = true;
    }
  }

  void _onUp(PointerUpEvent event) {
    final down = _down;
    _down = null;
    if (down == null || _moved || !_grabbed) return _forget();
    final first = _firstTap;
    if (first != null && (down - first).distance <= kTouchSlop) {
      _forget();
      // After the slider's own tap, which is resolved once this event is done.
      scheduleMicrotask(() {
        if (mounted) widget.onDoubleTap?.call();
      });
      return;
    }
    _forget();
    _firstTap = down;
    _window = Timer(kDoubleTapTimeout, _forget);
  }

  void _forget() {
    _window?.cancel();
    _window = null;
    _firstTap = null;
  }

  @override
  void dispose() {
    _forget();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final watching = widget.onDoubleTap != null;
    return Listener(
      onPointerDown: watching ? _onDown : null,
      onPointerMove: watching ? _onMove : null,
      onPointerUp: watching ? _onUp : null,
      onPointerCancel: watching ? (_) => _forget() : null,
      child: widget.child,
    );
  }
}
