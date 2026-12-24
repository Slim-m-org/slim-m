// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How somebody is pointing at the app, which is what density follows.
///
/// Law 2 of `docs/design/desktop-vs-mobile.md`: layout follows the window's
/// width, rows, menus and hints follow the pointer used last.
library;

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

enum AppPointerKind { touch, mouse }

/// Watches every pointer event and hands its kind to [AppTouchTargets.of].
///
/// A press is published only once every pointer is up and every menu and sheet
/// is closed, so nothing grows, shrinks or remounts under a gesture or behind
/// a menu that hangs on a row.
class AppPointerInput extends StatefulWidget {
  const AppPointerInput({
    super.key,
    required this.initial,
    required this.child,
  });

  /// What to assume before any pointer has been seen.
  final AppPointerKind initial;

  final Widget child;

  /// A first guess only, replaced by the first real pointer; never used for layout.
  static AppPointerKind initialFor(TargetPlatform platform) =>
      switch (platform) {
        TargetPlatform.android ||
        TargetPlatform.iOS ||
        TargetPlatform.fuchsia =>
          AppPointerKind.touch,
        TargetPlatform.linux ||
        TargetPlatform.macOS ||
        TargetPlatform.windows =>
          AppPointerKind.mouse,
      };

  /// The settled kind, or null with no [AppPointerInput] above.
  static AppPointerKind? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_PointerScope>()?.kind;

  /// The kind of the newest pointer, gesture in progress included; not a dependency.
  static AppPointerKind? latestOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_PointerScope>()?.input._latest;

  /// Keeps the settled kind until the returned callback runs; null with no [AppPointerInput] above.
  static VoidCallback? hold(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_PointerScope>()?.input._hold();

  @override
  State<AppPointerInput> createState() => _AppPointerInputState();
}

class _AppPointerInputState extends State<AppPointerInput> {
  late AppPointerKind _settled = widget.initial;
  late AppPointerKind _latest = widget.initial;
  final Set<int> _down = {};
  int _holds = 0;

  @override
  void initState() {
    super.initState();
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
  }

  @override
  void dispose() {
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
    super.dispose();
  }

  static AppPointerKind? _kindOf(PointerDeviceKind kind) => switch (kind) {
        PointerDeviceKind.touch ||
        PointerDeviceKind.stylus ||
        PointerDeviceKind.invertedStylus =>
          AppPointerKind.touch,
        PointerDeviceKind.mouse ||
        PointerDeviceKind.trackpad =>
          AppPointerKind.mouse,
        PointerDeviceKind.unknown => null,
      };

  void _onPointer(PointerEvent event) {
    switch (event) {
      case PointerDownEvent() || PointerPanZoomStartEvent():
        _down.add(event.pointer);
      case PointerUpEvent() || PointerCancelEvent() || PointerPanZoomEndEvent():
        _down.remove(event.pointer);
      case PointerHoverEvent() || PointerScrollEvent():
        break;
      default:
        return;
    }
    _latest = _kindOf(event.kind) ?? _latest;
    _settle();
  }

  void _settle() {
    if (_down.isEmpty && _holds == 0 && _latest != _settled) {
      setState(() => _settled = _latest);
    }
  }

  VoidCallback _hold() {
    _holds++;
    return () {
      _holds--;
      // A menu lets go while the tree is being torn down, where no rebuild may be asked for.
      scheduleMicrotask(() {
        if (mounted) _settle();
      });
    };
  }

  @override
  Widget build(BuildContext context) =>
      _PointerScope(input: this, kind: _settled, child: widget.child);
}

class _PointerScope extends InheritedWidget {
  const _PointerScope({
    required this.input,
    required this.kind,
    required super.child,
  });

  final _AppPointerInputState input;
  final AppPointerKind kind;

  @override
  bool updateShouldNotify(_PointerScope oldWidget) => oldWidget.kind != kind;
}
