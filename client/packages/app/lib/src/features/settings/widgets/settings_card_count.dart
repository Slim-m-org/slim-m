// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How many a card's list has, at the right of its title.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

class SettingsCardCount extends StatelessWidget {
  const SettingsCardCount(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Padding(
      // Lifts the smaller text onto the title's own baseline.
      padding: const EdgeInsets.only(bottom: AppSpacing.s4),
      child: Text(
        text,
        style: AppText.caption.copyWith(color: tokens.textSecondary),
      ),
    );
  }
}
