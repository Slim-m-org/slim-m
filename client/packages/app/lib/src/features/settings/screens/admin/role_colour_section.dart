// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A role's colour as one row that opens the picker, where how a name in it
/// reads on dark and on light is shown. Decision 0176.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../../widgets/anchored_popover_or_sheet.dart';
import '../../../../widgets/color_swatch_row.dart';
import '../../../../widgets/colour_picking.dart';
import '../../../members/widgets/role_color.dart';
import '../../widgets/settings_colour_row.dart';
import '../../widgets/settings_section_header.dart';
import 'role_name_previews.dart';

/// Where the picker opens for a role without a colour.
const _pickerStart = Color(0xFF3A7BD5);

const _none = 'None';
const _neutral = 'Neutral';

class RoleColourSection extends StatelessWidget {
  const RoleColourSection({
    super.key,
    required this.value,
    required this.name,
    required this.takesAnyColour,
    required this.onChanged,
  });

  final RoleColour value;

  /// Who the preview shows in the colour.
  final String name;

  /// False on a server that knows only the first ten of the palette.
  final bool takesAnyColour;

  /// Null shows the colour without letting it change.
  final ValueChanged<RoleColour>? onChanged;

  Future<void> _pick(BuildContext context) async {
    final index = chosenRoleIndex(value);
    final current = chosenRoleColor(value);
    final picked = await pickAppColour(
      context,
      initial: current ?? _pickerStart,
      label: 'Role colour',
      choices: [
        (
          label: _none,
          semanticLabel: 'No colour',
          tooltip: null,
          selected: current == null,
        ),
        (
          label: _neutral,
          semanticLabel: 'Neutral colour',
          tooltip: "Ordinary grey that hides lower roles' colours",
          selected: value.rgb == null && index == neutralRoleIndex,
        ),
      ],
      extraBuilder: (context, colour) => RoleNamePreviews(
        name: name,
        colour: (index: null, rgb: rgbOfColour(colour)),
      ),
    );
    if (picked == null || !context.mounted) return;
    final colour = picked.colour;
    if (colour == null) {
      onChanged?.call(
        picked.choice == _neutral
            ? (index: neutralRoleIndex, rgb: null)
            : noRoleColour,
      );
    } else if (current == null || rgbOfColour(colour) != rgbOfColour(current)) {
      onChanged?.call((index: null, rgb: rgbOfColour(colour)));
    }
  }

  /// The swatches in the picker's place, for a server that takes no other colour.
  Future<void> _pickOfTen(BuildContext context) async {
    final index = chosenRoleIndex(value);
    // Such a server refuses the neutral one too, unless it is there already.
    final choices = index == neutralRoleIndex
        ? rolePalette
        : rolePalette.sublist(0, neutralRoleIndex);
    Widget swatches(BuildContext surface) => ColorSwatchRow(
      label: 'Role colour',
      colors: [for (final entry in choices) entry.color],
      names: [for (final entry in choices) entry.name],
      selected: index,
      onSelect: (i) => Navigator.of(surface).pop((index: i, rgb: null)),
      onNone: () => Navigator.of(surface).pop(noRoleColour),
    );
    final picked = await showAnchoredPopoverOrSheet<RoleColour>(
      context,
      semanticLabel: 'Role colour',
      popoverBuilder: (surface) => AppMenu(
        width: kColourPickerWidth,
        padding: const EdgeInsets.all(AppSpacing.s12),
        children: [swatches(surface)],
      ),
      sheetBuilder: (surface) => Padding(
        padding: const EdgeInsets.all(AppSpacing.s16),
        child: swatches(surface),
      ),
    );
    if (picked != null && context.mounted) onChanged?.call(picked);
  }

  @override
  Widget build(BuildContext context) {
    final index = chosenRoleIndex(value);
    final colour = chosenRoleColor(value);
    final neutral = value.rgb == null && index == neutralRoleIndex;
    return SettingsSectionCard(
      topGap: AppSpacing.s20,
      children: [
        SettingsColourRow(
          label: 'Colour',
          semanticLabel: 'Role colour',
          colour: colour,
          value: colour == null
              ? _none
              : neutral
              ? _neutral
              : hexOfColour(colour),
          onTap: onChanged == null
              ? null
              : (row) =>
                    unawaited(takesAnyColour ? _pick(row) : _pickOfTen(row)),
        ),
      ],
    );
  }
}
