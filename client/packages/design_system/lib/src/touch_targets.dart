// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The input-class signal behind every control's `touch` flag.
library;

import 'package:flutter/widgets.dart';

import 'app_metrics.dart';
import 'pointer_input.dart';

/// Whether controls in this subtree should meet [AppSizes.rowTouch] rather
/// than [AppSizes.rowPointer].
///
/// Every control with a `touch` flag ([AppIconButton], [AppButton],
/// [AppListRow], [AppMenuItem]) resolves it through [of] when the caller
/// leaves it unset, so the density of a screen is decided once rather than at
/// each of its several dozen call sites. A control that must hold one density
/// whatever it is placed in still passes the flag itself, and that wins.
///
/// This exists because the flag alone did not work: it was built, documented
/// and tested, and every call site in the client forgot it, which left a
/// phone rendering 30pt targets against a 44pt platform minimum.
class AppTouchTargets extends InheritedWidget {
  const AppTouchTargets({
    super.key,
    required this.enabled,
    required super.child,
  });

  final bool enabled;

  /// An enclosing [AppTouchTargets] if there is one, then the pointer
  /// [AppPointerInput] saw last, and only with neither the window width.
  ///
  /// The width fallback keeps a bare widget tree, with no app around it, at
  /// touch density on a phone-sized surface.
  static bool of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<AppTouchTargets>();
    if (scope != null) return scope.enabled;
    final pointer = AppPointerInput.maybeOf(context);
    if (pointer != null) return pointer == AppPointerKind.touch;
    final width = MediaQuery.maybeSizeOf(context)?.width;
    return width != null && width < kCompactWidth;
  }

  @override
  bool updateShouldNotify(AppTouchTargets oldWidget) =>
      oldWidget.enabled != enabled;
}

/// Holds [child] at the density of the pointer that opened it, for a menu or a
/// sheet: a long press is still down when it appears, and it must not resize
/// on release. The page behind keeps its own density while [child] is up.
class AppDensityAtOpen extends StatefulWidget {
  const AppDensityAtOpen({super.key, required this.child});

  final Widget child;

  @override
  State<AppDensityAtOpen> createState() => _AppDensityAtOpenState();
}

class _AppDensityAtOpenState extends State<AppDensityAtOpen> {
  bool? _touch;
  VoidCallback? _release;

  @override
  void initState() {
    super.initState();
    _release = AppPointerInput.hold(context);
    if (context.getInheritedWidgetOfExactType<AppTouchTargets>() != null) {
      return;
    }
    final pointer = AppPointerInput.latestOf(context);
    if (pointer != null) _touch = pointer == AppPointerKind.touch;
  }

  @override
  void dispose() {
    _release?.call();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => switch (_touch) {
        final touch? => AppTouchTargets(enabled: touch, child: widget.child),
        null => widget.child,
      };
}
