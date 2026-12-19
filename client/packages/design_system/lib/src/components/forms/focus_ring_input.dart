// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether a focused control should draw its ring: only while the last thing
/// used was the keyboard.
///
/// [FocusHighlightMode.traditional] alone is not enough, as Flutter reports it
/// for a mouse too, so a click or a slider drag drew a ring nobody asked for.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

final focusRingInput = FocusRingInput._();

class FocusRingInput extends ChangeNotifier {
  FocusRingInput._();

  bool _pointerLast = false;

  bool get showsRing =>
      !_pointerLast &&
      FocusManager.instance.highlightMode == FocusHighlightMode.traditional;

  @override
  void addListener(VoidCallback listener) {
    if (!hasListeners) {
      GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
      HardwareKeyboard.instance.addHandler(_onKey);
      FocusManager.instance.addHighlightModeListener(_onMode);
    }
    super.addListener(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    final had = hasListeners;
    super.removeListener(listener);
    if (!had || hasListeners) return;
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
    HardwareKeyboard.instance.removeHandler(_onKey);
    FocusManager.instance.removeHighlightModeListener(_onMode);
    _pointerLast = false;
  }

  void _onPointer(PointerEvent event) {
    if (event is PointerDownEvent) _setPointerLast(true);
  }

  bool _onKey(KeyEvent event) {
    if (event is KeyDownEvent) _setPointerLast(false);
    return false;
  }

  void _onMode(FocusHighlightMode _) => notifyListeners();

  void _setPointerLast(bool value) {
    if (_pointerLast == value) return;
    _pointerLast = value;
    notifyListeners();
  }
}
