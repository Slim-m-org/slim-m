// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The open `@`, `#`, `:` or `/` trigger and which of its offers is current.
library;

import 'dart:math' show min;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:slimm_api/api.dart' show AppCommand;

import 'channel_links.dart';
import 'composer_autocomplete_items.dart';
import 'composer_autocomplete_query.dart';
import 'composer_text_controller.dart';

class ComposerAutocompleteController extends ChangeNotifier {
  AutocompleteQuery? _query;
  List<AutocompleteSuggestion> _suggestions = const [];
  int _selected = 0;

  AutocompleteQuery? get query => _query;
  List<AutocompleteSuggestion> get suggestions => _suggestions;
  int get selected => _selected;

  /// Whether the list is showing, and so owns the arrow, Tab and Enter keys.
  bool get isOpen => _query != null && _suggestions.isNotEmpty;

  /// Silent: the offers are rebuilt on every build from watched providers, and
  /// a shorter list pulls the current row back inside it.
  void setSuggestions(List<AutocompleteSuggestion> suggestions) {
    _suggestions = suggestions;
    _selected = suggestions.isEmpty
        ? 0
        : min(_selected, suggestions.length - 1);
  }

  /// Back to row one on a new trigger, so Enter takes whatever ranks first.
  void setQuery(AutocompleteQuery? query) {
    if (query == _query) return;
    _query = query;
    _selected = 0;
    notifyListeners();
  }

  void resetSelection() => _selected = 0;

  void select(int index) {
    _selected = index;
    notifyListeners();
  }

  void dismiss() {
    if (_query == null) return;
    _query = null;
    _selected = 0;
    notifyListeners();
  }

  /// Replaces the trigger span with the choice and closes the list; a `/gif`
  /// choice clears the field and hands over to [onGif] instead, and a bot's
  /// command with options to [onAppCommand], whose form asks for them.
  void accept(
    AutocompleteSuggestion suggestion,
    TextEditingController text, {
    required VoidCallback onGif,
    ValueChanged<AppCommand>? onAppCommand,
    required VoidCallback onInserted,
  }) {
    final query = _query;
    if (query == null) return;
    if (suggestion.label == '/gif') {
      dismiss();
      text.clear();
      onGif();
      return;
    }
    final command = suggestion.appCommand;
    if (onAppCommand != null && command != null && command.options.isNotEmpty) {
      dismiss();
      text.clear();
      onAppCommand(command);
      return;
    }
    text.value = TextEditingValue(
      text: text.text.replaceRange(query.start, query.end, suggestion.insert),
      selection: TextSelection.collapsed(
        offset: query.start + suggestion.insert.length,
      ),
    );
    final channel = suggestion.channel;
    if (channel != null && text is ComposerTextController) {
      text.addChannelLink(
        ChannelLink(start: query.start, name: channel.name, id: channel.id),
      );
    }
    onInserted();
    dismiss();
  }

  /// Escape, the arrows, and Tab or Enter to accept. Call only while [isOpen].
  KeyEventResult handleKey(
    KeyEvent event, {
    required void Function(AutocompleteSuggestion) onAccept,
  }) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      dismiss();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      select((_selected + 1) % _suggestions.length);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      select((_selected - 1 + _suggestions.length) % _suggestions.length);
      return KeyEventResult.handled;
    }
    // Both accept; Enter would otherwise send the half-typed trigger.
    if (key == LogicalKeyboardKey.tab || key == LogicalKeyboardKey.enter) {
      final keyboard = HardwareKeyboard.instance;
      // A held modifier is a global shortcut (Ctrl/Cmd+Tab cycles channels), not an accept.
      if (keyboard.isShiftPressed ||
          keyboard.isControlPressed ||
          keyboard.isMetaPressed) {
        return KeyEventResult.ignored;
      }
      onAccept(_suggestions[_selected]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }
}
