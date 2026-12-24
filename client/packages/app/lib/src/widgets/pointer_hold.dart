// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Tells a list below whether a pointer rests on it or a finger is down, so
/// it can put off reordering until then.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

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

  void _update() => _held.value = _hovering || _fingers.isNotEmpty;

  void _lift(PointerEvent event) {
    _fingers.remove(event.pointer);
    _update();
  }

  @override
  void dispose() {
    _held.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
    opaque: false,
    onEnter: (_) {
      _hovering = true;
      _update();
    },
    onExit: (_) {
      _hovering = false;
      _update();
    },
    child: Listener(
      onPointerDown: (event) {
        _fingers.add(event.pointer);
        _update();
      },
      onPointerUp: _lift,
      onPointerCancel: _lift,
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
