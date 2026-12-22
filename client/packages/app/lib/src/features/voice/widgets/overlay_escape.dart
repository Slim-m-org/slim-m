// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Escape for a card drawn beside the routed tree, which no key reaches on its own.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/app_lock_controller.dart';

/// Runs [onEscape] on Escape anywhere in the window, without taking focus.
///
/// The key is read ahead of the focus tree, so the page's own shortcuts keep working
/// while the card is up. It leaves a dialog, the palette or any text field such as the
/// composer alone: someone typing there keeps the keyboard, and the card is still a click away.
/// Nor does it act behind the lock screen, whose focus barrier an early handler skips.
class OverlayEscape extends ConsumerStatefulWidget {
  const OverlayEscape({
    super.key,
    required this.onEscape,
    this.enabled = true,
    required this.child,
  });

  final VoidCallback onEscape;

  /// False while another card covers this one. Pass what the last build saw: every early
  /// handler runs for one key, so a fresh read would see the top card already closed.
  final bool enabled;
  final Widget child;

  @override
  ConsumerState<OverlayEscape> createState() => _OverlayEscapeState();
}

class _OverlayEscapeState extends ConsumerState<OverlayEscape> {
  @override
  void initState() {
    super.initState();
    FocusManager.instance.addEarlyKeyEventHandler(_onKey);
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_onKey);
    super.dispose();
  }

  KeyEventResult _onKey(KeyEvent event) {
    final keyboard = HardwareKeyboard.instance;
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape ||
        keyboard.isControlPressed ||
        keyboard.isShiftPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed ||
        !widget.enabled ||
        ref.read(appLockControllerProvider) ||
        _someoneIsTyping()) {
      return KeyEventResult.ignored;
    }
    widget.onEscape();
    return KeyEventResult.handled;
  }

  bool _someoneIsTyping() {
    final focused = FocusManager.instance.primaryFocus?.context;
    if (focused == null || !focused.mounted) return false;
    return ModalRoute.of(focused) is PopupRoute ||
        focused.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
