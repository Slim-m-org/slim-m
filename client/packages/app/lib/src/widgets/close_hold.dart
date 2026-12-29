// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What keeps a surface that closes by itself open: an unsaved field, an open
/// menu, a finger on a slider. Each says so here, and does nothing elsewhere.
library;

import 'package:flutter/widgets.dart';

typedef CloseHolds = Set<bool Function()>;

/// The holds of the surface around [child].
class CloseHoldScope extends InheritedWidget {
  const CloseHoldScope({super.key, required this.holds, required super.child});

  final CloseHolds holds;

  /// Keeps the surface around [context] open while [holds] answers true.
  /// Call the result to withdraw it.
  static VoidCallback register(BuildContext context, bool Function() holds) {
    final scope = context.getInheritedWidgetOfExactType<CloseHoldScope>();
    scope?.holds.add(holds);
    return () => scope?.holds.remove(holds);
  }

  @override
  bool updateShouldNotify(CloseHoldScope oldWidget) => false;
}

/// Holds the surface while a pointer is down on [child].
class CloseHoldWhilePressed extends StatefulWidget {
  const CloseHoldWhilePressed({super.key, required this.child});

  final Widget child;

  @override
  State<CloseHoldWhilePressed> createState() => _CloseHoldWhilePressedState();
}

class _CloseHoldWhilePressedState extends State<CloseHoldWhilePressed> {
  final _down = <int>{};
  late final VoidCallback _release;

  @override
  void initState() {
    super.initState();
    _release = CloseHoldScope.register(context, () => _down.isNotEmpty);
  }

  @override
  void dispose() {
    _release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (e) => _down.add(e.pointer),
    onPointerUp: (e) => _down.remove(e.pointer),
    onPointerCancel: (e) => _down.remove(e.pointer),
    child: widget.child,
  );
}
