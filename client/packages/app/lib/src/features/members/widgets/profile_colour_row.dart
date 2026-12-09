// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Identity card's profile colour row: the colour of the avatar ring, the
/// member card accent and the canvas cursor, set apart from the banner image.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/color_swatch_row.dart';
import '../../settings/widgets/settings_section_header.dart';
import 'identity_row.dart';
import 'profile_colour_field.dart';

/// The six presets and the custom swatch.
const int _tiles = 7;

class ProfileColourRow extends StatelessWidget {
  const ProfileColourRow({super.key});

  @override
  Widget build(BuildContext context) {
    final inset = SettingsRowMetrics.of(context).inset;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const IdentityRow(
          title: 'Ring, card accent and cursor',
          caption: 'Profile colour',
          trailing: [],
        ),
        LayoutBuilder(
          builder: (context, box) {
            // Touch tiles may not fit inside the row inset on a phone, so the row then uses the card's full width.
            final spare =
                (box.maxWidth - ColorSwatchRow.widthOf(context, _tiles)) / 2;
            return Padding(
              padding: EdgeInsets.fromLTRB(
                spare.clamp(0, inset),
                0,
                spare.clamp(0, inset),
                AppSpacing.s12,
              ),
              child: const ProfileColourField(),
            );
          },
        ),
      ],
    );
  }
}
