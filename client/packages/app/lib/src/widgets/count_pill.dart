// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How many are waiting, in the accent's fill: `7`, and `99+` past two digits.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

class CountPill extends StatelessWidget {
  const CountPill(this.count, {super.key, this.size = AppSizes.icon16});

  final int count;

  /// The least width and height; the number may widen it, and larger text both.
  final double size;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Container(
      constraints: BoxConstraints(minWidth: size, minHeight: size),
      padding: EdgeInsets.symmetric(
        horizontal: size > AppSizes.icon16 ? 6 : AppSpacing.s4,
      ),
      decoration: BoxDecoration(
        color: tokens.accentFill,
        borderRadius: BorderRadius.circular(AppRadii.full),
      ),
      child: Center(
        widthFactor: 1,
        heightFactor: 1,
        child: Text(
          count > 99 ? '99+' : '$count',
          textAlign: TextAlign.center,
          style: AppText.micro.copyWith(
            color: tokens.accentOn,
            fontWeight: AppWeights.semi,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
  }
}
