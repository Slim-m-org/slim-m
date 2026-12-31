// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A card row for a colour: its label, and the colour as a swatch with its
/// code. The whole row is the control.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import 'settings_search.dart';
import 'settings_section_header.dart';

class SettingsColourRow extends StatelessWidget {
  const SettingsColourRow({
    super.key,
    required this.label,
    required this.colour,
    required this.value,
    required this.onTap,
    this.semanticLabel,
  });

  final String label;

  /// Null draws an empty swatch, for no colour.
  final Color? colour;

  /// The colour's code, or the word for having none.
  final String value;

  /// Handed the context of the swatch and code, to hang a popover beside; null dims the row.
  final ValueChanged<BuildContext>? onTap;

  /// Defaults to [label].
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final valueKey = GlobalObjectKey(context);
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final metrics = SettingsRowMetrics.of(context);
    final onTap = this.onTap;
    final row = ConstrainedBox(
      constraints: BoxConstraints(minHeight: metrics.minHeight),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: metrics.inset,
          vertical: metrics.vertical,
        ),
        child: Center(
          heightFactor: 1,
          // Large text on a small phone has no room for both on one line.
          child: SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: AppSpacing.s16,
              runSpacing: AppSpacing.s4,
              children: [
                Text(
                  label,
                  style: AppText.ui.copyWith(color: tokens.textPrimary),
                ),
                Row(
                  key: valueKey,
                  mainAxisSize: MainAxisSize.min,
                  spacing: AppSpacing.s8,
                  children: [
                    _Swatch(colour: colour),
                    Text(
                      value,
                      style: AppText.caption.copyWith(
                        color: tokens.textSecondary,
                        fontFamily: AppFonts.mono,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return SettingsHighlightTarget(
      label: label,
      child: Semantics(
        container: true,
        button: true,
        enabled: onTap != null,
        label: '${semanticLabel ?? label}, $value',
        child: Opacity(
          opacity: onTap == null ? 0.6 : 1,
          child: InkWell(
            onTap: onTap == null ? null : () => onTap(valueKey.currentContext!),
            child: ExcludeSemantics(child: row),
          ),
        ),
      ),
    );
  }
}

class _Swatch extends StatelessWidget {
  const _Swatch({required this.colour});

  final Color? colour;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    // White on a light card is nothing but its edge.
    final lost =
        colour == null || contrastRatio(colour!, tokens.surfaceRaised) < 1.3;
    return Container(
      width: AppSizes.icon20,
      height: AppSizes.icon20,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: colour ?? tokens.surfaceSunken,
        border: lost ? Border.all(color: tokens.borderStrong) : null,
      ),
    );
  }
}
