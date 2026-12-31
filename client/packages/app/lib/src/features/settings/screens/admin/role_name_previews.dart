// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A name in a role colour on the dark and on the light theme, as one slim
/// line, saying so where the colour is shown lighter or darker.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../members/widgets/role_color.dart';

class RoleNamePreviews extends StatelessWidget {
  const RoleNamePreviews({super.key, required this.name, required this.colour});

  final String name;
  final RoleColour colour;

  /// "lighter" or "darker" where the colour itself would be hard to read.
  String? _shift(Color? shown) {
    final chosen = chosenRoleColor(colour);
    if (shown == null || chosen == null || shown == chosen) return null;
    return shown.computeLuminance() > chosen.computeLuminance()
        ? 'lighter'
        : 'darker';
  }

  @override
  Widget build(BuildContext context) {
    final sides = [
      for (final (theme, tokens) in [
        ('Dark', AppTokens.dark),
        ('Light', AppTokens.light),
      ])
        (
          theme: theme,
          tokens: tokens,
          shown: roleNameColor(colour, [
            tokens.surfaceBase,
            tokens.rowHoverFillOnBase,
          ]),
        ),
    ];
    final notes = [
      for (final side in sides)
        if (_shift(side.shown) case final shift?)
          '$shift on ${side.theme.toLowerCase()}',
    ];
    final outer = Theme.of(context).extension<AppTokens>()!;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: AppSpacing.s4,
      children: [
        Row(
          spacing: AppSpacing.s8,
          children: [
            for (final side in sides)
              Expanded(
                child: Semantics(
                  container: true,
                  label: switch (_shift(side.shown)) {
                    final shift? => 'Preview, ${side.theme}, shown $shift',
                    null => 'Preview, ${side.theme}',
                  },
                  excludeSemantics: true,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.s8,
                      vertical: AppSpacing.s4,
                    ),
                    decoration: BoxDecoration(
                      color: side.tokens.surfaceBase,
                      borderRadius: BorderRadius.circular(AppRadii.control),
                      border: Border.all(color: outer.borderSubtle),
                    ),
                    child: Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppText.caption.copyWith(
                        color: side.shown ?? side.tokens.textPrimary,
                        fontWeight: AppWeights.semi,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
        if (notes.isNotEmpty)
          Text(
            'Shown ${notes.join(', ')}.',
            style: AppText.caption.copyWith(color: outer.textSecondary),
          ),
      ],
    );
  }
}
