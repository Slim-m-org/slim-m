// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Tells a list below whether a pointer rests on it or a finger is down, so
/// it can put off reordering until then. A mouse left lying there lets go
/// after a while, so the list never stays old for hours.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// How long a mouse may lie still before it stops counting; up to twice this in practice.
const pointerHoldIdle = Duration(seconds: 10);

class PointerHold extends StatefulWidget {
  const PointerHold({super.key, required this.child});

  final Widget child;

  /// Null where no [PointerHold] is above.
  static ValueListenable<bool>? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_HoldScope>()?.held;

  @override
  State<PointerHold> createState() => _PointerHoldState();
}

class _PointerHoldState extends State<PointerHold> {
  final _held = ValueNotifier(false);
  final _fingers = <int>{};
  bool _hovering = false;
  bool _moved = false;
  Timer? _idle;

  void _update() {
    // A finger can outlive the screen it went down on.
    if (mounted) _held.value = _hovering || _fingers.isNotEmpty;
  }

  void _mouseMoved(PointerEvent _) {
    _moved = true;
    if (_hovering) return;
    _hovering = true;
    _idle ??= Timer.periodic(pointerHoldIdle, (_) => _checkIdle());
    _update();
  }

  void _checkIdle() {
    if (_moved) {
      _moved = false;
      return;
    }
    _mouseGone();
  }

  void _mouseGone() {
    _idle?.cancel();
    _idle = null;
    _hovering = false;
    _update();
  }

  void _lift(PointerEvent event) {
    _fingers.remove(event.pointer);
    _update();
  }

  @override
  void dispose() {
    _idle?.cancel();
    _held.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
    opaque: false,
    onEnter: _mouseMoved,
    onHover: _mouseMoved,
    onExit: (_) => _mouseGone(),
    child: Listener(
      onPointerDown: (event) {
        _fingers.add(event.pointer);
        _update();
      },
      onPointerUp: _lift,
      onPointerCancel: _lift,
      // A wheel turn moves the rows under a mouse that itself lies still.
      onPointerSignal: _mouseMoved,
      child: _HoldScope(held: _held, child: widget.child),
    ),
  );
}

class _HoldScope extends InheritedWidget {
  const _HoldScope({required this.held, required super.child});

  final ValueListenable<bool> held;

  @override
  bool updateShouldNotify(_HoldScope oldWidget) => held != oldWidget.held;
}
