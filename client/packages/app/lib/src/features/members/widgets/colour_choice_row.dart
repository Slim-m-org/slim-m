// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One of the profile's colours: a settings row that opens the picker.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/colour_picking.dart';
import '../../settings/widgets/settings_colour_row.dart';
import '../../settings/widgets/settings_section_header.dart';

class ColourChoiceRow extends StatelessWidget {
  const ColourChoiceRow({
    super.key,
    required this.label,
    required this.colour,
    required this.onPicked,
    this.error,
    this.onDismissError,
  });

  final String label;

  /// The colour in use, or null while the profile has not loaded.
  final Color? colour;

  /// Told only of a colour other than the one in use, so a preset stays one.
  final ValueChanged<Color>? onPicked;

  final String? error;
  final VoidCallback? onDismissError;

  Future<void> _pick(BuildContext context, Color current) async {
    final picked = await pickAppColour(context, initial: current, label: label);
    final next = picked?.colour;
    if (next == null || !context.mounted) return;
    if (hexOfColour(next) != hexOfColour(current)) onPicked?.call(next);
  }

  @override
  Widget build(BuildContext context) {
    final inset = SettingsRowMetrics.of(context).inset;
    final colour = this.colour;
    final row = SettingsColourRow(
      label: label,
      colour: colour,
      value: colour == null ? '' : hexOfColour(colour),
      onTap: colour == null || onPicked == null
          ? null
          : (row) => unawaited(_pick(row, colour)),
    );
    final error = this.error;
    if (error == null) return row;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        row,
        Padding(
          padding: EdgeInsets.fromLTRB(inset, 0, inset, AppSpacing.s12),
          child: AppErrorState(message: error, onDismiss: onDismissError),
        ),
      ],
    );
  }
}
