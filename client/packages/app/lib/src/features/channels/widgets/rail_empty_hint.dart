// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import 'channel_rail_reorder.dart' show kRailRowInset;

/// Says a section is empty where its rows would be, so its header is not left bare.
class RailEmptyHint extends StatelessWidget {
  const RailEmptyHint(this.text, {super.key, required this.depth});

  final String text;

  /// How many category levels in, so it lines up with that section's rows.
  final int depth;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        AppSpacing.s8 + kRailRowInset * depth,
        AppSpacing.s4,
        AppSpacing.s8,
        AppSpacing.s4,
      ),
      child: Text(
        text,
        style: AppText.caption.copyWith(color: tokens.textSecondary),
      ),
    );
  }
}
