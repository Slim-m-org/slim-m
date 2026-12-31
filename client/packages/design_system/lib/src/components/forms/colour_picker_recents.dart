// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The colour picker's one line of shortcuts: the recent colours, and whatever
/// can be chosen instead of a colour.
library;

import 'package:flutter/material.dart';

import '../../app_metrics.dart';
import '../../app_tokens.dart';
import '../../colour_hex.dart';
import '../core/button.dart';
import 'focusable_tap_target.dart';

/// A choice beside the recent colours, such as no colour at all.
class ColourPickerChoice {
  const ColourPickerChoice({
    required this.label,
    required this.onTap,
    this.semanticLabel,
    this.tooltip,
    this.selected = false,
  });

  final String label;
  final VoidCallback onTap;
  final String? semanticLabel;
  final String? tooltip;
  final bool selected;
}

class ColourPickerRecents extends StatelessWidget {
  const ColourPickerRecents({
    super.key,
    required this.colours,
    required this.choices,
    required this.onColour,
  });

  final List<Color> colours;
  final List<ColourPickerChoice> choices;
  final ValueChanged<Color> onColour;

  @override
  Widget build(BuildContext context) {
    // Wraps rather than squeezes: three touch targets and two words outgrow 320.
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: AppSpacing.s8,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final colour in colours)
              _RecentSwatch(colour: colour, onTap: () => onColour(colour)),
          ],
        ),
        if (choices.isNotEmpty)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [for (final choice in choices) _choice(choice)],
          ),
      ],
    );
  }

  Widget _choice(ColourPickerChoice choice) {
    final button = Semantics(
      container: true,
      button: true,
      selected: choice.selected,
      label: choice.semanticLabel ?? choice.label,
      onTap: choice.onTap,
      excludeSemantics: true,
      child: AppButton(
        label: choice.label,
        variant: choice.selected
            ? AppButtonVariant.secondary
            : AppButtonVariant.ghost,
        onPressed: choice.onTap,
      ),
    );
    final tooltip = choice.tooltip;
    return tooltip == null
        ? button
        : Tooltip(message: tooltip, excludeFromSemantics: true, child: button);
  }
}

class _RecentSwatch extends StatelessWidget {
  const _RecentSwatch({required this.colour, required this.onTap});

  final Color colour;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    // The ring's margin makes up the rest of the row's target.
    const ring = 2 * (focusRingGap + focusRingWidth);
    final side = minHitExtent(context) - ring;
    final target = FocusableTapTarget(
      semanticLabel: 'Recent colour ${hexOfColour(colour)}',
      onTap: onTap,
      ringRadius: AppRadii.full,
      builder: (context, focused, hovered) => SizedBox.square(
        dimension: side,
        child: Center(
          child: Container(
            width: AppSizes.icon20,
            height: AppSizes.icon20,
            decoration: BoxDecoration(
              color: colour,
              shape: BoxShape.circle,
              border: Border.all(
                color: hovered ? tokens.textPrimary : tokens.borderStrong,
              ),
            ),
          ),
        ),
      ),
    );
    return Semantics(container: true, child: target);
  }
}
