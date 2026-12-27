// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The text box a canvas note is typed into, carrying the composer's input
/// features: `@` member autocomplete, `:` emoji autocomplete and shortcode
/// conversion, markdown shortcuts, list continuation and an emoji picker.
///
/// Every piece is the composer's own widget or pure function; this file only
/// wires them to a field that has no send row.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../emoji/providers/space_emoji_provider.dart';
import '../../composer/widgets/composer_autocomplete.dart';
import '../../composer/widgets/composer_autocomplete_items.dart';
import '../../composer/widgets/composer_autocomplete_query.dart';
import '../../composer/widgets/composer_list_keys.dart';
import '../../composer/widgets/composer_markdown_shortcuts.dart';
import '../../composer/widgets/composer_send_focus.dart';
import '../../composer/widgets/composer_shortcodes.dart';
import '../../emoji/widgets/emoji_field_picker.dart';
import '../../members/providers/member_presence.dart' show membersProvider;
import 'canvas_note_limits.dart';

class CanvasNoteField extends ConsumerStatefulWidget {
  const CanvasNoteField({
    super.key,
    required this.controller,
    required this.focusNode,
    this.onSave,
    this.onCancel,
    this.hintText,
    this.minLines = 3,
    this.maxLines = 8,
    this.inPlaceStyle,
    this.tapRegionGroupId,
    this.onTapOutside,
    this.refusals,
  });

  final TextEditingController controller;
  final FocusNode focusNode;

  /// Ctrl or Cmd plus Enter; plain Enter is a new line.
  final VoidCallback? onSave;
  final VoidCallback? onCancel;
  final String? hintText;
  final int minLines;
  final int maxLines;

  /// Set when the field is the note itself: borderless, filling its box in this style, with its suggestions floated above it and no emoji button.
  final TextStyle? inPlaceStyle;

  /// The group a tap on the note's own bar belongs to, so it is not an outside tap.
  final Object? tapRegionGroupId;
  final VoidCallback? onTapOutside;

  /// Bumped when an insert from outside the field was refused at the cap.
  final Listenable? refusals;

  @override
  ConsumerState<CanvasNoteField> createState() => _CanvasNoteFieldState();
}

class _CanvasNoteFieldState extends ConsumerState<CanvasNoteField> {
  final _listKeys = ComposerListKeys();
  AutocompleteQuery? _query;
  int _selected = 0;
  bool _full = false;
  final _suggestionsLink = LayerLink();
  final _suggestionsPortal = OverlayPortalController();

  /// The text's length at the last change: a cut paste lands at the cap, so
  /// only taking something out makes room again.
  late int _length = widget.controller.text.length;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onChange);
    widget.refusals?.addListener(_markFull);
    // The field's own node: text editing handles the arrows above it, so an ancestor would run too late.
    widget.focusNode.onKeyEvent = _onKey;
  }

  @override
  void didUpdateWidget(covariant CanvasNoteField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onChange);
      widget.controller.addListener(_onChange);
    }
    if (oldWidget.focusNode != widget.focusNode) {
      oldWidget.focusNode.onKeyEvent = null;
      widget.focusNode.onKeyEvent = _onKey;
    }
  }

  @override
  void dispose() {
    widget.focusNode.onKeyEvent = null;
    widget.controller.removeListener(_onChange);
    widget.refusals?.removeListener(_markFull);
    super.dispose();
  }

  void _onChange() {
    final shrank = widget.controller.text.length < _length;
    _length = widget.controller.text.length;
    if (_full && shrank) setState(() => _full = false);
    final query = _supportedQuery(
      autocompleteQueryAt(
        widget.controller.text,
        widget.controller.selection.baseOffset,
      ),
    );
    if (query == _query) return;
    setState(() {
      _query = query;
      _selected = 0;
    });
  }

  /// Slash commands run on send, which a note never does.
  AutocompleteQuery? _supportedQuery(AutocompleteQuery? query) {
    if (query == null) return null;
    return switch (query.kind) {
      AutocompleteKind.mention || AutocompleteKind.emoji => query,
      AutocompleteKind.channel ||
      AutocompleteKind.command ||
      AutocompleteKind.botCommand ||
      AutocompleteKind.botOption => null,
    };
  }

  List<AutocompleteSuggestion> _suggestions() {
    final query = _query;
    if (query == null) return const [];
    return autocompleteSuggestions(
      query: query,
      custom: ref.watch(spaceEmojiProvider),
      members: ref.watch(membersProvider).valueOrNull ?? const [],
    );
  }

  void _accept(AutocompleteSuggestion suggestion, {bool tap = false}) {
    final query = _query;
    if (query == null) return;
    final text = widget.controller.text;
    _setIfFits(
      TextEditingValue(
        text: text.replaceRange(query.start, query.end, suggestion.insert),
        selection: TextSelection.collapsed(
          offset: query.start + suggestion.insert.length,
        ),
      ),
    );
    if (tap) {
      reattachFieldAfterButtonSend(context, widget.focusNode);
    } else {
      widget.focusNode.requestFocus();
    }
  }

  bool _fits(String text) => noteWireBytes(text) <= maxNoteTextBytes;

  /// Programmatic edits bypass the field's formatter, so they meet the same limit here.
  void _setIfFits(TextEditingValue value) {
    if (_fits(value.text)) {
      widget.controller.value = value;
    } else {
      _markFull();
    }
  }

  void _markFull() {
    if (!_full) setState(() => _full = true);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final suggestions = _suggestions();
    if (_query != null && suggestions.isNotEmpty) {
      final handled = _onAutocompleteKey(event, suggestions);
      if (handled != KeyEventResult.ignored) return handled;
    }
    // An open IME composition owns Enter: it confirms the candidate.
    if (widget.controller.value.composing.isValid) {
      return KeyEventResult.ignored;
    }
    if (_isPlainEnter(event)) {
      _setIfFits(applyListAwareEnter(widget.controller.value));
      return KeyEventResult.handled;
    }
    return _listKeys.handle(event, widget.controller);
  }

  bool _isPlainEnter(KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return false;
    final keyboard = HardwareKeyboard.instance;
    return event.logicalKey == LogicalKeyboardKey.enter &&
        !keyboard.isControlPressed &&
        !keyboard.isMetaPressed;
  }

  KeyEventResult _onAutocompleteKey(
    KeyEvent event,
    List<AutocompleteSuggestion> suggestions,
  ) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      setState(() => _query = null);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      setState(() => _selected = (_selected + 1) % suggestions.length);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      setState(
        () => _selected =
            (_selected - 1 + suggestions.length) % suggestions.length,
      );
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.tab || key == LogicalKeyboardKey.enter) {
      final keyboard = HardwareKeyboard.instance;
      if (keyboard.isControlPressed || keyboard.isMetaPressed) {
        return KeyEventResult.ignored;
      }
      _accept(suggestions[_selected.clamp(0, suggestions.length - 1)]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _insertEmoji(String emoji) {
    widget.focusNode.requestFocus();
    if (!insertEmojiWithinNoteCap(widget.controller, emoji)) _markFull();
  }

  Widget _inPlace(AppTokens tokens, List<AutocompleteSuggestion> suggestions) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final show = suggestions.isNotEmpty;
      if (show && !_suggestionsPortal.isShowing) _suggestionsPortal.show();
      if (!show && _suggestionsPortal.isShowing) _suggestionsPortal.hide();
    });
    return AppOverlayPortal(
      overlayLocation: OverlayChildLocation.rootOverlay,
      controller: _suggestionsPortal,
      overlayChildBuilder: (_) => CompositedTransformFollower(
        link: _suggestionsLink,
        targetAnchor: Alignment.topLeft,
        followerAnchor: Alignment.bottomLeft,
        child: Align(
          alignment: Alignment.bottomLeft,
          child: SizedBox(
            width: 280,
            child: TextFieldTapRegion(
              groupId: widget.tapRegionGroupId ?? EditableText,
              child: Material(
                type: MaterialType.transparency,
                child: ComposerAutocomplete(
                  suggestions: suggestions,
                  selected: _selected,
                  onPick: (s) => _accept(s, tap: true),
                  onHover: (i) => setState(() => _selected = i),
                ),
              ),
            ),
          ),
        ),
      ),
      child: CompositedTransformTarget(
        link: _suggestionsLink,
        child: Stack(
          clipBehavior: Clip.none,
          fit: StackFit.expand,
          children: [
            _inPlaceField(tokens),
            if (_full)
              Align(
                alignment: Alignment.bottomLeft,
                child: FractionalTranslation(
                  translation: const Offset(0, 1),
                  child: Text(
                    noteFullSentence,
                    style: AppText.caption.copyWith(color: tokens.dangerText),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _inPlaceField(AppTokens tokens) {
    return ComposerShortcodes(
      controller: widget.controller,
      expand: true,
      showPreview: false,
      child: CallbackShortcuts(
        bindings: _bindings(),
        child: Semantics(
          label: widget.hintText,
          child: TextField(
            controller: widget.controller,
            focusNode: widget.focusNode,
            groupId: widget.tapRegionGroupId ?? EditableText,
            onTapOutside: (_) => widget.onTapOutside?.call(),
            expands: true,
            minLines: null,
            maxLines: null,
            textAlignVertical: TextAlignVertical.top,
            keyboardType: TextInputType.multiline,
            inputFormatters: [NoteByteLimitFormatter(onRefused: _markFull)],
            style: widget.inPlaceStyle,
            cursorColor: tokens.accent,
            decoration: InputDecoration(
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              filled: false,
              isDense: true,
              contentPadding: EdgeInsets.zero,
              hintText: widget.hintText,
              hintStyle: widget.inPlaceStyle?.copyWith(
                color: tokens.textSecondary,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Map<ShortcutActivator, VoidCallback> _bindings() => {
    ...emphasisShortcuts(widget.controller),
    if (widget.onSave != null) ...{
      const SingleActivator(LogicalKeyboardKey.enter, control: true):
          widget.onSave!,
      const SingleActivator(LogicalKeyboardKey.enter, meta: true):
          widget.onSave!,
    },
    if (widget.onCancel != null)
      const SingleActivator(LogicalKeyboardKey.escape): widget.onCancel!,
  };

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final suggestions = _suggestions();
    if (widget.inPlaceStyle != null) return _inPlace(tokens, suggestions);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ComposerAutocomplete(
          suggestions: suggestions,
          selected: _selected,
          onPick: (s) => _accept(s, tap: true),
          onHover: (i) => setState(() => _selected = i),
        ),
        ComposerShortcodes(
          controller: widget.controller,
          child: CallbackShortcuts(
            bindings: _bindings(),
            child: EmojiFieldPicker(
              semanticLabel: 'Insert emoji',
              onSelect: _insertEmoji,
              builder: (context, button) => Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    // Named outside the field too: its hint leaves the accessible name once there is text.
                    child: Semantics(
                      label: widget.hintText,
                      child: TextField(
                        controller: widget.controller,
                        focusNode: widget.focusNode,
                        minLines: widget.minLines,
                        maxLines: widget.maxLines,
                        keyboardType: TextInputType.multiline,
                        inputFormatters: [
                          NoteByteLimitFormatter(onRefused: _markFull),
                        ],
                        style: AppText.body.copyWith(color: tokens.textPrimary),
                        cursorColor: tokens.accent,
                        decoration: InputDecoration(
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          filled: false,
                          isDense: true,
                          contentPadding: EdgeInsets.zero,
                          hintText: widget.hintText,
                        ),
                      ),
                    ),
                  ),
                  button,
                ],
              ),
            ),
          ),
        ),
        if (_full)
          Text(
            noteFullSentence,
            style: AppText.caption.copyWith(color: tokens.dangerText),
          ),
      ],
    );
  }
}
