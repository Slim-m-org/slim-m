// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The row of labels under a slider, with the one nearest the thumb picked out.
library;

import 'package:flutter/material.dart';

import '../../app_tokens.dart';
import '../../app_typography.dart';

class SliderTickLabels extends StatelessWidget {
  const SliderTickLabels({
    super.key,
    required this.ticks,
    required this.fraction,
  });

  final List<String> ticks;

  /// Where the thumb is along the track, from 0 to 1.
  final double fraction;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final nearest = (fraction.clamp(0.0, 1.0) * (ticks.length - 1)).round();
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        for (var i = 0; i < ticks.length; i++)
          Text(
            ticks[i],
            style: AppText.micro.copyWith(
              color: i == nearest ? tokens.accent : tokens.textSecondary,
              fontFamily: AppFonts.mono,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
      ],
    );
  }
}
