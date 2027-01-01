// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A single-line text field. The source design fixes three heights (sm 32,
/// md 38, lg 44) and a constant body-size font across all three: size only
/// changes the row, never the type, matching the rest of this system's
/// "the row grows, nothing else about it changes" convention.
///
/// Focus is drawn as two rings: the inner 1px border swaps to accent-fill and
/// the 2px ring outside it is accent-ring. Neither is `focusRing`, because the
/// source design authors this control's own focus treatment explicitly (a
/// `focused` prop), unlike the other form controls, which do not model focus at
/// all and so fall back to this package's own accessibility ring.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show TextInputFormatter;

import '../../app_icons.dart';
import '../../app_metrics.dart';
import '../../app_tokens.dart';
import '../../app_typography.dart';
import '../../text_context_menu.dart';
import '../core/icon_button.dart';
import 'code_point_limit.dart';

enum AppInputSize { sm, md, lg }

class AppInput extends StatefulWidget {
  const AppInput({
    super.key,
    this.controller,
    this.focusNode,
    this.placeholder,
    this.size = AppInputSize.md,
    this.icon,
    this.trailing,
    this.helperText,
    this.errorText,
    this.invalid = false,
    this.enabled = true,
    this.readOnly = false,
    this.mono = false,
    this.obscureText = false,
    this.autofocus = false,
    this.keyboardType,
    this.textInputAction,
    this.inputFormatters,
    this.maxLength,
    this.counterNearLimit = true,
    this.counterMax,
    this.autofillHints,
    this.autocorrect = true,
    this.onChanged,
    this.onSubmitted,
    this.onEditingComplete,
    this.semanticLabel,
    this.minLines,
    this.maxLines,
    this.quiet = false,
    this.scrollPadding = const EdgeInsets.all(20),
  });

  final TextEditingController? controller;
  final FocusNode? focusNode;
  final String? placeholder;
  final AppInputSize size;

  /// A leading glyph, built by the caller rather than by this widget: the
  /// source component renders `icon` as an already-built node, not a raw
  /// glyph it sizes and colours itself.
  final Widget? icon;

  /// A widget placed after the text, such as a keyboard-shortcut hint or a
  /// clear button. Also caller-built, for the same reason as [icon], and
  /// because a `Kbd` component belongs to `components/core`, not here.
  final Widget? trailing;

  /// A note under the field that [errorText] takes the place of while there
  /// is one, so the form keeps its height when an error appears.
  final String? helperText;

  /// Not in the source design, which has no error state at all. Kept because
  /// a form field without one is not viable; it borrows [AppTokens.dangerText]
  /// and [AppTokens.dangerBorder] rather than inventing new colours.
  final String? errorText;

  /// Draws the error border without a message, for a field that shares an
  /// error shown under another one.
  final bool invalid;
  final bool enabled;

  /// The text can still be selected and copied, but no longer changed.
  final bool readOnly;

  /// Switches to `--font-mono`, used for invite codes and server addresses.
  final bool mono;
  final bool obscureText;
  final bool autofocus;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;

  /// Rejects a keystroke before it ever becomes a character in the field,
  /// which is the only place a caller can refuse "not a digit" outright
  /// rather than accepting it and parsing the mistake out later.
  final List<TextInputFormatter>? inputFormatters;

  /// The most characters the field takes, matching the server's cap for it, so
  /// a value the server would refuse cannot be typed or pasted in.
  final int? maxLength;

  /// Shows the [maxLength] count once the value nears it, so the cap is seen
  /// before it cuts. Off for a fixed-length code, where the count is noise.
  final bool counterNearLimit;

  /// A soft limit: typing may run past it, and a counter under the field turns
  /// red when it does so the caller's save check can refuse with a reason.
  final int? counterMax;

  /// Passed straight through to the platform's autofill, so a password
  /// manager can recognise a credential field drawn in this chrome.
  final Iterable<String>? autofillHints;
  final bool autocorrect;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  /// Setting it replaces the default of unfocusing on done, so focus stays.
  final VoidCallback? onEditingComplete;
  final String? semanticLabel;

  /// Setting either makes the field grow with its text between these bounds
  /// instead of holding one fixed-height line.
  final int? minLines;
  final int? maxLines;

  /// A hairline instead of the strong outline at rest, for a search field led by
  /// its own icon, where the fill and the icon already say what it is.
  final bool quiet;

  /// Room kept clear around the field when focus scrolls it above the keyboard.
  final EdgeInsets scrollPadding;

  @override
  State<AppInput> createState() => _AppInputState();
}

class _AppInputState extends State<AppInput> {
  late final FocusNode _focusNode;
  bool _ownsFocusNode = false;
  bool _focused = false;
  bool _revealed = false;

  @override
  void initState() {
    super.initState();
    _ownsFocusNode = widget.focusNode == null;
    _focusNode = widget.focusNode ?? FocusNode();
    _focusNode.addListener(_handleFocusChange);
  }

  void _handleFocusChange() => setState(() => _focused = _focusNode.hasFocus);

  @override
  void dispose() {
    _focusNode.removeListener(_handleFocusChange);
    if (_ownsFocusNode) _focusNode.dispose();
    super.dispose();
  }

  /// The design's three sizes (32/38/44) do not line up with any existing
  /// AppSizes control-height token (controlMd is 34, controlLg is 38, and
  /// there is no 32 or 44 step besides rowTouch, which is a hit-target floor
  /// rather than a size). Reported as a token gap rather than bent to fit;
  /// these are the design's own numbers.
  double get _height => switch (widget.size) {
        AppInputSize.sm => 32,
        AppInputSize.md => 38,
        AppInputSize.lg => 44,
      };

  // Only read when there is no controller to listen to instead.
  String _uncontrolledText = '';

  /// The counter's limit, and whether it shows only once the value nears it.
  (int, bool)? get _counter => switch ((widget.counterMax, widget.maxLength)) {
        (final soft?, _) => (soft, false),
        (null, final hard?) when widget.counterNearLimit => (hard, true),
        _ => null,
      };

  void _onChanged(String value) {
    if (_counter != null && widget.controller == null) {
      setState(() => _uncontrolledText = value);
    }
    widget.onChanged?.call(value);
  }

  /// The share of a hard cap past which its counter appears.
  static const _nearLimit = 0.8;

  Widget _counterLine(AppTokens tokens, int max, {required bool nearOnly}) {
    Widget count(String text) {
      final length = inputCharCount(text);
      if (nearOnly && length < max * _nearLimit) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(top: AppSpacing.s4),
        // Its own node, so the count never merges into the field's label.
        child: Semantics(
          container: true,
          child: Align(
            alignment: Alignment.centerRight,
            child: Text(
              '$length/$max',
              style: AppText.micro.copyWith(
                color: length > max ? tokens.dangerText : tokens.textSecondary,
              ),
            ),
          ),
        ),
      );
    }

    final controller = widget.controller;
    return controller == null
        ? count(_uncontrolledText)
        : ListenableBuilder(
            listenable: controller,
            builder: (context, _) => count(controller.text),
          );
  }

  bool get _multiline => widget.minLines != null || widget.maxLines != null;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final hasMessage = (widget.errorText ?? '').isNotEmpty;
    final hasError = hasMessage || widget.invalid;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _ring(tokens, _field(tokens, hasError)),
        if (_counter case (final max, final nearOnly))
          _counterLine(tokens, max, nearOnly: nearOnly),
        if (hasMessage || widget.helperText != null) ...[
          const SizedBox(height: AppSpacing.s4),
          _beneath(tokens, hasMessage),
        ],
      ],
    );
  }

  Widget _beneath(AppTokens tokens, bool hasMessage) {
    final error = Semantics(
      liveRegion: true,
      child: Text(
        widget.errorText ?? '',
        style: AppText.caption
            .copyWith(color: tokens.dangerText, fontFamily: AppFonts.sans),
      ),
    );
    final helper = widget.helperText;
    if (helper == null) return error;
    return IndexedStack(
      index: hasMessage ? 1 : 0,
      children: [
        Text(
          helper,
          style: AppText.caption
              .copyWith(color: tokens.textSecondary, fontFamily: AppFonts.sans),
        ),
        error,
      ],
    );
  }

  // Accent-fill on focus, not `focusRing`: this control authors its own focus
  // treatment. See the library doc at the top of the file.
  Color _borderColor(AppTokens tokens, bool hasError) {
    if (!widget.enabled) return tokens.borderSubtle;
    if (hasError) return tokens.dangerBorder;
    if (_focused) return tokens.accentFill;
    return widget.quiet ? tokens.borderSubtle : tokens.borderStrong;
  }

  Widget _field(AppTokens tokens, bool hasError) {
    final textStyle = AppText.body.copyWith(
      color: tokens.textPrimary,
      fontFamily: widget.mono ? AppFonts.mono : AppFonts.sans,
    );

    return Container(
      // A floor, not a fixed height: at a large text scale the line outgrows 38.
      constraints: _multiline ? null : BoxConstraints(minHeight: _height),
      padding: EdgeInsets.symmetric(
        horizontal: AppSpacing.s12,
        vertical: _multiline ? AppSpacing.s8 : 0,
      ),
      decoration: BoxDecoration(
        color: widget.enabled ? tokens.surfaceRaised : tokens.surfaceSunken,
        borderRadius: BorderRadius.circular(AppRadii.control),
        border: Border.all(color: _borderColor(tokens, hasError)),
      ),
      child: Row(
        children: [
          if (widget.icon != null) ...[
            widget.icon!,
            const SizedBox(width: AppSpacing.s8)
          ],
          // On the field itself: a trailing button or the reveal toggle is a node of its own, and a label above both named neither.
          Expanded(
            child: Semantics(
              container: true,
              label: widget.semanticLabel,
              // Glyph ink such as a tall stack of accents paints past the line box; keep it in the field.
              child: ClipRect(child: _textField(tokens, textStyle)),
            ),
          ),
          if (widget.obscureText) ...[
            const SizedBox(width: AppSpacing.s8),
            _revealToggle(),
          ],
          if (widget.trailing != null) ...[
            const SizedBox(width: AppSpacing.s8),
            widget.trailing!
          ],
        ],
      ),
    );
  }

  Widget _revealToggle() => AppIconButton(
        icon: _revealed ? AppIcons.hideSecret : AppIcons.revealSecret,
        semanticLabel: _revealed ? 'Hide password' : 'Show password',
        tooltip: _revealed ? 'Hide password' : 'Show password',
        size: AppIconButtonSize.sm,
        iconSize: AppSizes.icon16,
        onPressed: widget.enabled
            ? () => setState(() => _revealed = !_revealed)
            : null,
      );

  /// A placeholder the label already says would be announced after it again.
  bool get _hintRepeatsLabel {
    final placeholder = widget.placeholder;
    if (placeholder == null || placeholder.isEmpty) return false;
    return widget.semanticLabel?.contains(placeholder) ?? false;
  }

  Widget _textField(AppTokens tokens, TextStyle textStyle) {
    return TextField(
      scrollPadding: widget.scrollPadding,
      controller: widget.controller,
      focusNode: _focusNode,
      // Live Text is noise in every field here; see its own library.
      contextMenuBuilder: textContextMenuWithoutScanText,
      enabled: widget.enabled,
      readOnly: widget.readOnly,
      obscureText: widget.obscureText && !_revealed,
      minLines: widget.minLines,
      maxLines: _multiline ? widget.maxLines : 1,
      autofocus: widget.autofocus,
      keyboardType: widget.keyboardType,
      textInputAction: widget.textInputAction,
      inputFormatters: [
        ...?widget.inputFormatters,
        if (widget.maxLength case final max?) CodePointLengthLimit(max),
      ],
      autofillHints: widget.autofillHints,
      autocorrect: widget.autocorrect,
      onChanged: _onChanged,
      onSubmitted: widget.onSubmitted,
      onEditingComplete: widget.onEditingComplete,
      style: textStyle,
      cursorColor: tokens.accentFill,
      decoration: InputDecoration(
        isDense: true,
        border: InputBorder.none,
        // The inner field opts out of the global boxed-input theme
        // entirely: this component draws its own chrome.
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
        filled: false,
        hintText: _hintRepeatsLabel ? null : widget.placeholder,
        hint: _hintRepeatsLabel
            ? ExcludeSemantics(
                child: Text(
                  widget.placeholder!,
                  style: textStyle.copyWith(color: tokens.textSecondary),
                  maxLines: _multiline ? null : 1,
                  overflow: TextOverflow.ellipsis,
                ),
              )
            : null,
        hintStyle: textStyle.copyWith(color: tokens.textSecondary),
        contentPadding: EdgeInsets.zero,
      ),
    );
  }

  // The ring is painted outside the box, so the box itself is the layout edge and gaining focus never shifts layout.
  Widget _ring(AppTokens tokens, Widget field) {
    final ring = _focused && widget.enabled ? tokens.accentRing : null;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        if (ring != null)
          Positioned.fill(
            left: -_ringOutset,
            top: -_ringOutset,
            right: -_ringOutset,
            bottom: -_ringOutset,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: Border.all(color: ring, width: 2),
                  borderRadius: BorderRadius.circular(AppRadii.control + 2),
                ),
              ),
            ),
          ),
        // The whole box is the target; the text line alone left most of it dead to a tap.
        MouseRegion(
          cursor: widget.enabled ? SystemMouseCursors.text : MouseCursor.defer,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            // The field inside already says everything a screen reader needs.
            excludeFromSemantics: true,
            onTap: widget.enabled ? _focusNode.requestFocus : null,
            child: field,
          ),
        ),
      ],
    );
  }

  static const _ringOutset = 4.0;
}
