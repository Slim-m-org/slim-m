// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The palette's field as filters are typed into it: the word being typed,
/// and finished filter words lifted out into chips.
library;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../messages/providers/message_search_query.dart';
import 'person_names.dart';

typedef _Span = ({int start, int end});

/// Where the value of a `from:` or `mentions:` in [word] starts; null for any
/// other word, and for a quoted value, which says itself where it ends.
int? _nameStart(String word) {
  final colon = word.indexOf(':');
  final key = colon > 0 ? SearchKey.named(word.substring(0, colon)) : null;
  final isPerson = key == SearchKey.from || key == SearchKey.mentions;
  return isPerson && !word.startsWith('"', colon + 1) ? colon + 1 : null;
}

/// The words of [text], where a person's name of several words is one.
List<_Span> _spans(String text, int caret, PersonNames names) {
  final words = searchWordSpans(text);
  final spans = <_Span>[];
  for (var i = 0; i < words.length; i++) {
    final (:start, :end) = words[i];
    final from = _nameStart(text.substring(start, end));
    if (from == null) {
      spans.add(words[i]);
      continue;
    }
    String name(int until) => text.substring(start + from, until);
    var whole = i;
    var reached = i;
    for (var j = i; j < words.length; j++) {
      if (!names.goesOn(name(words[j].end))) break;
      reached = j;
      if (names.called(name(words[j].end)) != null) whole = j;
    }
    final isLast = reached == words.length - 1;
    if (caret > start && caret <= words[reached].end) {
      spans.add((start: start, end: words[reached].end));
      i = reached;
    } else if (isLast && caret > start && names.goesOn(name(caret))) {
      // The space typed last belongs to a name that goes on behind it.
      spans.add((start: start, end: caret));
      i = reached;
    } else {
      spans.add((start: start, end: words[whole].end));
      i = whole;
    }
  }
  return spans;
}

/// The filter [word] spells, a person's display name turned into their username.
SearchFilter? _filterFrom(String word, PersonNames names) {
  final filter = searchFilterFrom(word);
  if (filter == null) return null;
  final isPerson = switch (filter.key) {
    SearchKey.from || SearchKey.mentions => true,
    _ => false,
  };
  final person = isPerson ? names.called(filter.value) : null;
  return person == null
      ? filter
      : SearchFilter(filter.key, person.username, label: person.displayName);
}

/// The word the caret is at the end of, and where it starts; empty after a space.
({int start, String word}) wordBeforeCaret(
  TextEditingValue value, {
  PersonNames? names,
}) {
  final caret = _caret(value);
  for (final span in _spans(value.text, caret, names ?? PersonNames.none)) {
    if (span.start < caret && caret <= span.end) {
      return (start: span.start, word: value.text.substring(span.start, caret));
    }
  }
  return (start: caret, word: '');
}

/// [value] with the word before the caret replaced by [replacement], caret after it.
TextEditingValue replaceWordBeforeCaret(
  TextEditingValue value,
  String replacement, {
  PersonNames? names,
}) {
  final caret = _caret(value);
  final (:start, :word) = wordBeforeCaret(value, names: names);
  final text =
      value.text.substring(0, start) +
      replacement +
      value.text.substring(caret);
  return TextEditingValue(
    text: text,
    selection: TextSelection.collapsed(offset: start + replacement.length),
  );
}

/// Every finished filter word in [value] (one a space already follows) moved
/// out into [filters], and what is left of the text with the caret kept in place.
({List<SearchFilter> filters, TextEditingValue value}) takeFinishedFilters(
  TextEditingValue value, {
  PersonNames? names,
}) {
  final known = names ?? PersonNames.none;
  final text = value.text;
  final caret = _caret(value);
  final filters = <SearchFilter>[];
  final kept = StringBuffer();
  var newCaret = caret;
  var at = 0;
  for (final span in _spans(text, caret, known)) {
    final finished = span.end < text.length && span.end < caret;
    final filter = finished
        ? _filterFrom(text.substring(span.start, span.end), known)
        : null;
    if (filter == null) continue;
    filters.add(filter);
    kept.write(text.substring(at, span.start));
    // The space after the word goes with it, so no double space is left behind.
    final cut = span.end + 1;
    newCaret -= cut - span.start;
    at = cut;
  }
  if (filters.isEmpty) return (filters: filters, value: value);
  kept.write(text.substring(at));
  return (
    filters: filters,
    value: TextEditingValue(
      text: kept.toString(),
      selection: TextSelection.collapsed(offset: newCaret),
    ),
  );
}

int _caret(TextEditingValue value) {
  final offset = value.selection.extentOffset;
  return offset < 0 || offset > value.text.length ? value.text.length : offset;
}

/// The palette's search field and its chips, edited as one: a finished filter
/// word becomes a chip, a picked suggestion replaces the word that asked for
/// it, and Backspace at the very start takes the last chip back off.
class PaletteField {
  PaletteField({
    List<SearchFilter> filters = const [],
    String text = '',
    required this.onEdited,
    this.onLeftAtStart,
    this.names,
  }) : filters = [...filters],
       controller = TextEditingController.fromValue(
         TextEditingValue(
           text: text,
           selection: TextSelection.collapsed(offset: text.length),
         ),
       );

  final List<SearchFilter> filters;

  /// Runs after every edit, typed or picked.
  final VoidCallback onEdited;

  /// Left arrow at the very start of the field, for focus to step onto the chips.
  final VoidCallback? onLeftAtStart;

  /// Whose names may be typed after `from:`, asked at every edit.
  final PersonNames Function()? names;

  final TextEditingController controller;
  late final focusNode = FocusNode(onKeyEvent: _onKey);

  String get text => controller.text;

  /// The word before the caret, which suggestions complete.
  String get word =>
      wordBeforeCaret(controller.value, names: names?.call()).word;

  /// The word being typed already names a filter key (`from:al`).
  bool get typingValue {
    final colon = word.indexOf(':');
    return colon > 0 && SearchKey.named(word.substring(0, colon)) != null;
  }

  /// The name being typed for a person's filter; null while it is no such word.
  String? get typingName => switch (_nameStart(word)) {
    null => null,
    final start => word.substring(start),
  };

  /// For the field's `onChanged`: lifts finished filter words into chips.
  void typed() {
    final taken = takeFinishedFilters(controller.value, names: names?.call());
    if (taken.filters.isNotEmpty) {
      controller.value = taken.value;
      filters.addAll(taken.filters);
    }
    onEdited();
  }

  /// Replaces the whole text, caret at its end.
  void setText(String text) {
    controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    _edited();
  }

  /// [word] becomes the key being typed, ready for its value.
  void completeKey(String word) {
    controller.value = replaceWordBeforeCaret(
      controller.value,
      word,
      names: names?.call(),
    );
    _edited();
  }

  /// [filter] becomes a chip in place of the word that was typing it.
  void add(SearchFilter filter) {
    controller.value = replaceWordBeforeCaret(
      controller.value,
      '',
      names: names?.call(),
    );
    filters.add(filter);
    _edited();
  }

  void remove(SearchFilter filter) {
    filters.remove(filter);
    _edited();
  }

  void _edited() {
    typed();
    focusNode.requestFocus();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final selection = controller.selection;
    final atStart = selection.isCollapsed && selection.baseOffset <= 0;
    if (event is! KeyDownEvent || !atStart || filters.isEmpty) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.backspace) {
      remove(filters.last);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft &&
        onLeftAtStart != null) {
      onLeftAtStart!();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void dispose() {
    controller.dispose();
    focusNode.dispose();
  }
}
