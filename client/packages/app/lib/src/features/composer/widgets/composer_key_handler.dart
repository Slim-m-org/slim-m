// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The composer field's key interception, one place for every shortcut.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';

import 'composer_autocomplete_controller.dart';
import 'composer_autocomplete_items.dart';
import 'composer_clipboard_paste.dart';
import 'composer_list_keys.dart';

class ComposerKeyHandler {
  ComposerKeyHandler({
    required this.text,
    required this.autocomplete,
    required this.onPasteChord,
    required this.onEditLast,
    required this.onAccept,
  });

  final TextEditingController text;
  final ComposerAutocompleteController autocomplete;
  final VoidCallback onPasteChord;
  final Future<void> Function() onEditLast;
  final void Function(AutocompleteSuggestion) onAccept;
  final ComposerListKeys _listKeys = ComposerListKeys();

  /// Intercepts the keys the list needs on the field's own focus node, since text editing handles arrows above the field and an ancestor would run after the caret moved.
  /// The paste check sits above the autocomplete guard and never returns `handled`, so Flutter's own text paste is untouched.
  KeyEventResult handle(FocusNode node, KeyEvent event) {
    if (isClipboardPasteChord(event)) onPasteChord();
    // Bare Up in an empty composer edits the last message; typed text moves the caret, and a held modifier is a shell shortcut (Alt+Up on web).
    if (event is KeyDownEvent &&
        text.text.isEmpty &&
        event.logicalKey == LogicalKeyboardKey.arrowUp &&
        !_modified()) {
      unawaited(onEditLast());
      return KeyEventResult.handled;
    }
    if (!autocomplete.isOpen) return _listKeys.handle(event, text);
    final composing = text.value.composing.isValid;
    final result = autocomplete.handleKey(
      event,
      onAccept: onAccept,
      composing: composing,
    );
    // An Enter the list leaves alone still continues a list, as with it closed.
    if (result == KeyEventResult.ignored &&
        !composing &&
        event.logicalKey == LogicalKeyboardKey.enter) {
      return _listKeys.handle(event, text);
    }
    return result;
  }

  static bool _modified() {
    final keyboard = HardwareKeyboard.instance;
    return keyboard.isAltPressed ||
        keyboard.isControlPressed ||
        keyboard.isMetaPressed ||
        keyboard.isShiftPressed;
  }
}
