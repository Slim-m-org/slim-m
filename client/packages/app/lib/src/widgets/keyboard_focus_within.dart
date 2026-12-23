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
  KeyboardFocusWithin(this._onChanged, {this.anyKey = false}) {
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

  /// While focus is inside, every key press is the keyboard at work, typing too.
  final bool anyKey;

  final VoidCallback _onChanged;
  bool _within = false;
  bool _pointerLast = false;

  bool get holds => _within && !_pointerLast;

  /// From the subtree's own [Focus]. A click's focus is covered by [_pointerLast],
  /// so a Tab just after a mouse move still counts.
  void changed(bool focused) {
    _update(
      () => _within =
          focused &&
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

  // Not Escape: it dismisses, and hands off after it the controls should idle away.
  bool _onKey(KeyEvent event) {
    if (event is KeyDownEvent && _isUse(event.logicalKey)) {
      _update(() => _pointerLast = false);
    }
    return false;
  }

  bool _isUse(LogicalKeyboardKey key) =>
      focusKeys.contains(key) ||
      // Not a modifier: push to talk is often one, pressed with the hands elsewhere.
      (anyKey &&
          _within &&
          key != LogicalKeyboardKey.escape &&
          !_modifiers.contains(key));

  static final Set<LogicalKeyboardKey> _modifiers = {
    LogicalKeyboardKey.shiftLeft,
    LogicalKeyboardKey.shiftRight,
    LogicalKeyboardKey.controlLeft,
    LogicalKeyboardKey.controlRight,
    LogicalKeyboardKey.altLeft,
    LogicalKeyboardKey.altRight,
    LogicalKeyboardKey.metaLeft,
    LogicalKeyboardKey.metaRight,
  };

  void _update(VoidCallback change) {
    final held = holds;
    change();
    if (holds != held) _onChanged();
  }
}
