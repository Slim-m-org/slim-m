// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The six preset swatches and a custom one, at the inset of a settings card.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/color_swatch_row.dart';
import '../../settings/widgets/settings_section_header.dart';

/// Spoken names for [AppCanvasColors.cursors], in the same order.
const _colourNames = ['Pink', 'Purple', 'Blue', 'Orange', 'Green', 'Magenta'];

/// The six presets and the custom swatch.
const int _tiles = 7;

class ColourChoiceRow extends StatelessWidget {
  const ColourChoiceRow({
    super.key,
    required this.label,
    required this.preset,
    required this.custom,
    required this.onPreset,
    required this.onCustom,
    required this.pickerStart,
    this.error,
    this.onDismissError,
  });

  /// What is being chosen, read before each swatch's name.
  final String label;

  /// The chosen preset's index, or null when it is [custom] or not known.
  final int? preset;
  final Color? custom;

  /// Null, like [onCustom], while the profile has not loaded.
  final ValueChanged<int>? onPreset;
  final ValueChanged<Color>? onCustom;

  /// The colour the custom picker opens on.
  final Color pickerStart;

  final String? error;
  final VoidCallback? onDismissError;

  Future<void> _pick(BuildContext context) async {
    final colour = await showAppColourPicker(context, initial: pickerStart);
    if (colour != null && context.mounted) onCustom?.call(colour);
  }

  @override
  Widget build(BuildContext context) {
    final inset = SettingsRowMetrics.of(context).inset;
    return LayoutBuilder(
      builder: (context, box) {
        // Touch tiles may not fit inside the row inset on a phone, so the row then uses the card's full width.
        final spare =
            (box.maxWidth - ColorSwatchRow.widthOf(context, _tiles)) / 2;
        final side = spare.clamp(0.0, inset);
        return Padding(
          padding: EdgeInsets.fromLTRB(side, 0, side, AppSpacing.s12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: AppSpacing.s8,
            children: [
              ColorSwatchRow(
                label: label,
                colors: AppCanvasColors.cursors,
                names: _colourNames,
                selected: preset,
                onSelect: onPreset,
                custom: CustomSwatch(
                  label: 'Custom',
                  colour: custom,
                  onTap: onCustom == null ? null : () => _pick(context),
                ),
              ),
              if (error case final error?)
                AppErrorState(message: error, onDismiss: onDismissError),
            ],
          ),
        );
      },
    );
  }
}
