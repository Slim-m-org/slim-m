// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Focus that holds hover controls up, for as long as a keyboard is the one
/// using it.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Whether the focus inside a subtree is one a keyboard is using. A pointer
/// that moves or presses anywhere takes over until a key moves or uses focus
/// again, as a closing menu hands focus back to its button with the pointer
/// long gone.
class KeyboardFocusWithin {
  KeyboardFocusWithin(this._onChanged) {
    HardwareKeyboard.instance.addHandler(_onKey);
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
  }

  /// The keys that move or activate focus; push to talk and typing are not among them.
  static final Set<LogicalKeyboardKey> focusKeys = {
    LogicalKeyboardKey.tab,
    LogicalKeyboardKey.arrowUp,
    LogicalKeyboardKey.arrowDown,
    LogicalKeyboardKey.arrowLeft,
    LogicalKeyboardKey.arrowRight,
    LogicalKeyboardKey.enter,
    LogicalKeyboardKey.space,
  };

  final VoidCallback _onChanged;
  bool _within = false;
  bool _pointerLast = false;

  bool get holds => _within && !_pointerLast;

  /// From the subtree's own [Focus]; [byPointer] marks focus a click left behind.
  void changed(bool focused, {required bool byPointer}) {
    _update(
      () => _within =
          focused &&
          !byPointer &&
          FocusManager.instance.highlightMode == FocusHighlightMode.traditional,
    );
  }

  void reset() => _within = false;

  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
  }

  void _onPointer(PointerEvent event) {
    if (event is PointerDownEvent || event is PointerHoverEvent) {
      _update(() => _pointerLast = true);
    }
  }

  // Escape counts too: it hands focus back, and the keyboard is what did it.
  bool _onKey(KeyEvent event) {
    if (event is KeyDownEvent &&
        (focusKeys.contains(event.logicalKey) ||
            event.logicalKey == LogicalKeyboardKey.escape)) {
      _update(() => _pointerLast = false);
    }
    return false;
  }

  void _update(VoidCallback change) {
    final held = holds;
    change();
    if (holds != held) _onChanged();
  }
}
