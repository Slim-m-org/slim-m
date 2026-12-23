// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Tells a keyboard the person hid, which leaves its field focused, from one that was never on the screen.
/// The inset alone cannot: it is zero with a hardware or floating keyboard too, whose caret must stay.
library;

import 'package:flutter/widgets.dart';

/// Remembers which field the on-screen keyboard was last up for; the app mounts one above its navigator.
class OnScreenKeyboardWatch extends StatefulWidget {
  const OnScreenKeyboardWatch({super.key, required this.child});

  final Widget child;

  @override
  State<OnScreenKeyboardWatch> createState() => _OnScreenKeyboardWatchState();
}

class _OnScreenKeyboardWatchState extends State<OnScreenKeyboardWatch>
    with WidgetsBindingObserver {
  FocusNode? _upFor;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    FocusManager.instance.addListener(_look);
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_look);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeMetrics() => _look();

  void _look() {
    final focused = FocusManager.instance.primaryFocus;
    if (_keyboardUp(context)) {
      _upFor = focused;
    } else if (focused != _upFor) {
      _upFor = null;
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

// The shell strips the inset from MediaQuery in places; the view still has it.
bool _keyboardUp(BuildContext context) =>
    View.of(context).viewInsets.bottom > 0;

/// Whether the focused text field had the on-screen keyboard up and the person then hid it.
///
/// False without an [OnScreenKeyboardWatch] above [context], and for a keyboard that never took room on the screen.
bool onScreenKeyboardWasHidden(BuildContext context) {
  final focused = FocusManager.instance.primaryFocus;
  final watch = context.findAncestorStateOfType<_OnScreenKeyboardWatchState>();
  return focused != null &&
      watch?._upFor == focused &&
      !_keyboardUp(context) &&
      focused.context?.findAncestorWidgetOfExactType<EditableText>() != null;
}

/// Takes focus from a field whose keyboard the person hid, so whatever opens next has nothing to give it back to.
///
/// Every route goes through [HiddenKeyboardObserver]; call this for a menu that is not one.
void dropFocusFromHiddenKeyboard(BuildContext context) {
  if (onScreenKeyboardWasHidden(context)) {
    FocusManager.instance.primaryFocus?.unfocus();
  }
}

/// Keeps a hidden keyboard hidden over every page, sheet and dialog, whose closing gives the field its focus back.
///
/// A navigator hears only its own routes, so each needs one of these.
class HiddenKeyboardObserver extends NavigatorObserver {
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    final context = navigator?.context;
    if (previousRoute == null || context == null) return;
    dropFocusFromHiddenKeyboard(context);
  }
}
