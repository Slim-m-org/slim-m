// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The ten role colours as round swatches, for a server that knows no other.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

class ColorSwatchRow extends StatelessWidget {
  const ColorSwatchRow({
    super.key,
    required this.label,
    required this.colors,
    required this.names,
    required this.selected,
    required this.onSelect,
    required this.onNone,
  }) : assert(colors.length == names.length);

  /// What is being chosen, read before each swatch's name, e.g. "Role colour".
  final String label;
  final List<Color> colors;
  final List<String> names;

  /// The chosen index, or null when the choice is no colour.
  final int? selected;

  final ValueChanged<int> onSelect;
  final VoidCallback onNone;

  @override
  Widget build(BuildContext context) {
    final touch = AppTouchTargets.of(context);
    return Wrap(
      spacing: touch ? 0 : 2,
      runSpacing: touch ? 0 : 2,
      children: [
        _SwatchTile(
          label: '$label: No colour',
          tooltip: 'No colour',
          selected: selected == null,
          onTap: onNone,
        ),
        for (var i = 0; i < colors.length; i++)
          _SwatchTile(
            color: colors[i],
            label: '$label: ${names[i]}',
            tooltip: names[i],
            selected: selected == i,
            onTap: () => onSelect(i),
          ),
      ],
    );
  }
}

/// One round tile: a colour, or the mark for none.
class _SwatchTile extends StatelessWidget {
  const _SwatchTile({
    required this.label,
    required this.tooltip,
    required this.selected,
    required this.onTap,
    this.color,
  });

  /// The choice's name for a pointer; [label] is what a screen reader says.
  final String tooltip;
  final String label;
  final Color? color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final side = AppTouchTargets.of(context) ? AppSizes.rowTouch : 36.0;
    final fill = color;
    return Tooltip(
      message: tooltip,
      excludeFromSemantics: true,
      child: Semantics(
        button: true,
        selected: selected,
        label: label,
        child: InkWell(
          onTap: onTap,
          customBorder: const CircleBorder(),
          child: SizedBox.square(
            dimension: side,
            child: Center(
              child: Container(
                width: 36,
                height: 36,
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: selected ? tokens.textPrimary : Colors.transparent,
                    width: 2,
                  ),
                ),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: fill ?? tokens.surfaceSunken,
                    shape: BoxShape.circle,
                    border:
                        fill == null ||
                            contrastRatio(fill, tokens.surfaceRaised) < 1.3
                        ? Border.all(color: tokens.borderStrong)
                        : null,
                  ),
                  child: fill == null
                      ? Icon(
                          AppIcons.revoke,
                          size: AppSizes.icon16,
                          color: tokens.textSecondary,
                        )
                      : null,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
