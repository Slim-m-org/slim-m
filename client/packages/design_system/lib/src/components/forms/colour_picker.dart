// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A small colour picker: a saturation/value square, a hue slider, a preview
/// beside the hex field, the recent colours, and Cancel and Done.
///
/// It keeps nothing and opens nothing: the app hands it the recent colours and
/// picks the surface, in one helper of its own.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_metrics.dart';
import '../../app_tokens.dart';
import '../../app_typography.dart';
import '../../colour_contrast.dart';
import '../../colour_hex.dart';
import '../../touch_targets.dart';
import '../core/button.dart';
import 'colour_picker_recents.dart';
import 'colour_picker_surfaces.dart';
import 'focusable_tap_target.dart' show focusRingGap, focusRingWidth;
import 'input.dart';

export 'colour_picker_recents.dart' show ColourPickerChoice;

/// How wide the picker is in a popover or a dialog.
const double kColourPickerWidth = 280;

/// The height of the saturation and brightness square.
const double _squareHeight = 128;

/// Builds a line under the hex field from the colour as it is dragged or typed.
typedef ColourPickerExtraBuilder = Widget Function(
  BuildContext context,
  Color colour,
);

/// The square and slider reserve a focus ring; the rows below line up with their edge.
const _ringInset =
    EdgeInsets.symmetric(horizontal: focusRingGap + focusRingWidth);

class AppColourPicker extends StatefulWidget {
  const AppColourPicker({
    super.key,
    required this.initial,
    required this.onSave,
    required this.onCancel,
    this.onChanged,
    required this.recentColours,
    this.choices = const [],
    this.confirmLabel = 'Done',
    this.confirmVariant = AppButtonVariant.primary,
    this.extraBuilder,
    this.beside = false,
  });

  static const hexFieldKey = Key('colour_picker_hex');
  static const confirmKey = Key('colour_picker_confirm');

  /// Called with each colour as it is dragged or typed, for a live preview.
  final ValueChanged<Color>? onChanged;

  final Color initial;
  final ValueChanged<Color> onSave;
  final VoidCallback onCancel;

  /// The colours picked before, newest first; a tap takes one into the picker.
  final List<Color> recentColours;

  /// What can be chosen instead of a colour, such as none.
  final List<ColourPickerChoice> choices;

  final String confirmLabel;
  final AppButtonVariant confirmVariant;

  /// Extra lines under the hex field, rebuilt as the colour moves.
  final ColourPickerExtraBuilder? extraBuilder;

  /// The square and hue on the left, the fields and buttons on the right, for
  /// a picker opened inline in a wide form where height is short.
  final bool beside;

  @override
  State<AppColourPicker> createState() => _AppColourPickerState();
}

class _AppColourPickerState extends State<AppColourPicker> {
  late HSVColor _hsv = HSVColor.fromColor(widget.initial);
  late final _hex = TextEditingController(text: hexOfColour(widget.initial));
  String? _error;

  @override
  void dispose() {
    _hex.dispose();
    super.dispose();
  }

  void _fromSurface(HSVColor hsv) {
    setState(() {
      _hsv = hsv;
      _error = null;
      _hex.text = hexOfColour(hsv.toColor());
    });
    widget.onChanged?.call(hsv.toColor());
  }

  void _fromText(String text) {
    final colour = colourFromHexText(text);
    setState(() {
      _error = colour == null && text.trim().isNotEmpty
          ? 'Use a hex colour like #3A7BD5.'
          : null;
      if (colour == null) return;
      final parsed = HSVColor.fromColor(colour);
      final greyOrBlack = parsed.saturation == 0 || parsed.value == 0;
      _hsv = greyOrBlack ? parsed.withHue(_hsv.hue) : parsed;
    });
    if (colour != null) widget.onChanged?.call(colour);
  }

  void _takeRecent(Color colour) {
    _hex.text = hexOfColour(colour);
    _fromText(_hex.text);
  }

  Color? get _typed => colourFromHexText(_hex.text);

  void _save() {
    final colour = _typed;
    if (colour == null) {
      setState(() => _error = 'Use a hex colour like #3A7BD5.');
      return;
    }
    widget.onSave(colour);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final colour = _typed ?? _hsv.toColor();
    final touch = AppTouchTargets.of(context);
    final surfaces = [
      SizedBox(
        height: _squareHeight,
        child: SaturationValueSquare(
          hsv: _hsv,
          onChanged: _fromSurface,
          onSubmit: _save,
        ),
      ),
      HueSlider(hsv: _hsv, onChanged: _fromSurface, onSubmit: _save),
    ];
    final fields = [
      Padding(
        padding: _ringInset,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _PreviewChip(
              colour: colour,
              surface: tokens.surfaceRaised,
              height: touch ? AppSizes.rowTouch : _inputHeight,
            ),
            const SizedBox(width: AppSpacing.s8),
            Expanded(
              child: AppInput(
                key: AppColourPicker.hexFieldKey,
                controller: _hex,
                size: touch ? AppInputSize.lg : AppInputSize.md,
                mono: true,
                autocorrect: false,
                semanticLabel: 'Hex colour',
                placeholder: '#RRGGBB',
                errorText: _error,
                onChanged: _fromText,
                onSubmitted: (_) => _save(),
              ),
            ),
          ],
        ),
      ),
      if (widget.extraBuilder case final extra?) ...[
        const SizedBox(height: AppSpacing.s8),
        Padding(padding: _ringInset, child: extra(context, colour)),
      ],
      if (widget.recentColours.isNotEmpty || widget.choices.isNotEmpty) ...[
        const SizedBox(height: AppSpacing.s4),
        Padding(
          padding: _ringInset,
          child: ColourPickerRecents(
            colours: widget.recentColours,
            choices: widget.choices,
            onColour: _takeRecent,
          ),
        ),
      ],
      const SizedBox(height: AppSpacing.s8),
      Padding(padding: _ringInset, child: _buttons()),
    ];
    if (!widget.beside) {
      return _enterKeeps(Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ...surfaces,
          const SizedBox(height: AppSpacing.s4),
          ...fields,
        ],
      ));
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: AppSpacing.s16,
      children: [
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: surfaces,
          ),
        ),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: fields,
          ),
        ),
      ],
    );
  }

  /// Enter keeps the colour straight after opening, before anything else has
  /// the focus; a focused button still does its own thing.
  Widget _enterKeeps(Widget child) => Focus(
        autofocus: true,
        skipTraversal: true,
        includeSemantics: false,
        onKeyEvent: (node, event) {
          final enter = event.logicalKey == LogicalKeyboardKey.enter ||
              event.logicalKey == LogicalKeyboardKey.numpadEnter;
          if (!enter || event is! KeyDownEvent || !node.hasPrimaryFocus) {
            return KeyEventResult.ignored;
          }
          _save();
          return KeyEventResult.handled;
        },
        child: child,
      );

  Widget _buttons() => Row(
        mainAxisAlignment: MainAxisAlignment.end,
        spacing: AppSpacing.s8,
        children: [
          AppButton(
            label: 'Cancel',
            variant: AppButtonVariant.ghost,
            onPressed: widget.onCancel,
          ),
          AppButton(
            key: AppColourPicker.confirmKey,
            label: widget.confirmLabel,
            variant: widget.confirmVariant,
            disabled: _typed == null,
            onPressed: _save,
          ),
        ],
      );
}

/// Matches the hex field beside it at a pointer.
const double _inputHeight = 38;

class _PreviewChip extends StatelessWidget {
  const _PreviewChip({
    required this.colour,
    required this.surface,
    required this.height,
  });

  final Color colour;
  final Color surface;
  final double height;

  @override
  Widget build(BuildContext context) {
    final onColour = contrastRatio(colour, const Color(0xFFFFFFFF)) >= 4.5
        ? const Color(0xFFFFFFFF)
        : const Color(0xFF000000);
    return Semantics(
      container: true,
      label: 'Preview ${hexOfColour(colour)}',
      excludeSemantics: true,
      child: Container(
        width: 56,
        height: height,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: colour,
          borderRadius: BorderRadius.circular(AppRadii.control),
          border: Border.all(
            color: nudgeForContrast(colour, surface),
            width: 2,
          ),
        ),
        child: Text('Aa', style: AppText.ui.copyWith(color: onColour)),
      ),
    );
  }
}
