// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The value a slider shows over its thumb while it is dragged or keyed.
library;

import 'package:flutter/material.dart';

import '../../app_metrics.dart';
import '../../app_tokens.dart';
import '../../app_typography.dart';

class SliderValueBubble extends StatelessWidget {
  const SliderValueBubble({
    super.key,
    required this.text,
    required this.fraction,
    required this.inset,
  });

  final String text;

  /// Where the thumb is along the track, from 0 to 1.
  final double fraction;

  /// Where the track starts in from each side of the slider.
  final double inset;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Positioned.fill(
      child: IgnorePointer(
        child: LayoutBuilder(
          builder: (context, box) => Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned(
                left: inset + fraction * (box.maxWidth - 2 * inset),
                top: -AppSpacing.s4,
                child: FractionalTranslation(
                  translation: const Offset(-0.5, -1),
                  child: DecoratedBox(
                    // The tooltip's raised plate, so a bubble beside a tooltip reads as the same kind of label.
                    decoration: BoxDecoration(
                      color: tokens.surfaceRaised,
                      border: Border.all(color: tokens.borderStrong),
                      borderRadius: BorderRadius.circular(AppRadii.control),
                      boxShadow: AppShadows.canvasTile,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.s8,
                        vertical: AppSpacing.s4,
                      ),
                      child: Text(
                        text,
                        style: AppText.caption.copyWith(
                          fontFamily: AppFonts.mono,
                          color: tokens.textPrimary,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
