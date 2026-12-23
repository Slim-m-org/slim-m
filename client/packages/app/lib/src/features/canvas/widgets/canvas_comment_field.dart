// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The comment box: a text input with the composer's `@` suggestions above it.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../composer/widgets/composer_autocomplete.dart';
import '../../composer/widgets/composer_autocomplete_controller.dart';
import '../../composer/widgets/composer_autocomplete_items.dart';
import '../../composer/widgets/composer_autocomplete_query.dart';
import '../../composer/widgets/composer_autocomplete_watch.dart';
import '../../composer/widgets/composer_send_focus.dart';

class CanvasCommentField extends ConsumerStatefulWidget {
  const CanvasCommentField({
    super.key,
    required this.channelId,
    required this.controller,
    required this.onSubmit,
    this.placeholder = 'Add a comment',
    this.busy = false,
  });

  final String channelId;
  final TextEditingController controller;

  /// Enter without Shift, and the send button.
  final VoidCallback onSubmit;
  final String placeholder;
  final bool busy;

  @override
  ConsumerState<CanvasCommentField> createState() => _CanvasCommentFieldState();
}

class _CanvasCommentFieldState extends ConsumerState<CanvasCommentField> {
  final _autocomplete = ComposerAutocompleteController();
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onText);
    _autocomplete.addListener(_rebuild);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onText);
    _autocomplete
      ..removeListener(_rebuild)
      ..dispose();
    _focus.dispose();
    super.dispose();
  }

  void _rebuild() => setState(() {});

  void _onText() {
    final value = widget.controller.value;
    final query = autocompleteQueryAt(value.text, value.selection.baseOffset);
    _autocomplete.setQuery(
      query?.kind == AutocompleteKind.mention ? query : null,
    );
  }

  void _accept(AutocompleteSuggestion suggestion) => _autocomplete.accept(
    suggestion,
    widget.controller,
    onGif: () {},
    onInserted: _focus.requestFocus,
  );

  // Only a tap moves browser focus onto the row; a key accept keeps the live input.
  void _acceptTap(AutocompleteSuggestion suggestion) => _autocomplete.accept(
    suggestion,
    widget.controller,
    onGif: () {},
    onInserted: () => reattachFieldAfterButtonSend(context, _focus),
  );

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (_autocomplete.isOpen) {
      return _autocomplete.handleKey(event, onAccept: _accept);
    }
    // While composing, Enter confirms the input method's candidate.
    if (widget.controller.value.composing.isValid) {
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.enter &&
        !HardwareKeyboard.instance.isShiftPressed) {
      widget.onSubmit();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final suggestions = watchAutocompleteSuggestions(
      ref,
      query: _autocomplete.query,
      channelId: widget.channelId,
      slashCommands: const [],
      apps: const [],
      botCommands: const [],
      gifSearch: false,
    );
    _autocomplete.setSuggestions(suggestions);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_autocomplete.isOpen)
          ComposerAutocomplete(
            key: const ValueKey('canvas-comment-suggestions'),
            suggestions: _autocomplete.suggestions,
            selected: _autocomplete.selected,
            onPick: _acceptTap,
            onHover: _autocomplete.select,
          ),
        Focus(
          onKeyEvent: _onKey,
          child: AppInput(
            key: const ValueKey('canvas-comment-field'),
            controller: widget.controller,
            focusNode: _focus,
            placeholder: widget.placeholder,
            semanticLabel: widget.placeholder,
            minLines: 1,
            maxLines: 5,
            trailing: AppIconButton(
              icon: AppIcons.send,
              semanticLabel: 'Post comment',
              tooltip: 'Post comment',
              size: AppIconButtonSize.sm,
              busy: widget.busy,
              onPressed: widget.onSubmit,
            ),
          ),
        ),
      ],
    );
  }
}
