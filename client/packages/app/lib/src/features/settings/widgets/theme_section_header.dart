// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A section's title line on the Themes page, with its buttons, and the dashed tile a section shows when it holds nothing.
library;

import 'dart:ui' show PathMetric;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

class ThemeSectionHeader extends StatelessWidget {
  const ThemeSectionHeader({
    super.key,
    required this.title,
    this.actions = const [],
  });

  final String title;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.s24, bottom: 10),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: AppSizes.controlMd),
        child: Row(
          spacing: AppSpacing.s8,
          children: [
            Expanded(
              child: Semantics(
                header: true,
                child: Text(
                  title,
                  style: AppText.ui.copyWith(
                    color: tokens.textPrimary,
                    fontWeight: AppWeights.semi,
                  ),
                ),
              ),
            ),
            ...actions,
          ],
        ),
      ),
    );
  }
}

/// A section with nothing in it: what it holds and how to add one, in a
/// dashed tile inset like a card.
class ThemeEmptyTile extends StatelessWidget {
  const ThemeEmptyTile({super.key, required this.title, required this.next});

  final String title;

  /// The step that fills the section.
  final String next;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return CustomPaint(
      foregroundPainter: _DashedEdge(tokens.borderStrong),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.s16,
          vertical: AppSpacing.s20,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: AppText.ui.copyWith(color: tokens.textPrimary)),
            const SizedBox(height: 2),
            Text(
              next,
              style: AppText.caption.copyWith(color: tokens.textSecondary),
            ),
          ],
        ),
      ),
    );
  }
}

/// A one-pixel dashed rounded edge; Flutter has no dashed [Border].
class _DashedEdge extends CustomPainter {
  const _DashedEdge(this.colour);

  final Color colour;

  static const _dash = 4.0;
  static const _gap = 3.0;

  @override
  void paint(Canvas canvas, Size size) {
    final edge = RRect.fromRectAndRadius(
      (Offset.zero & size).deflate(0.5),
      const Radius.circular(AppRadii.card),
    );
    final paint = Paint()
      ..color = colour
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    for (final PathMetric metric in (Path()..addRRect(edge)).computeMetrics()) {
      for (var d = 0.0; d < metric.length; d += _dash + _gap) {
        canvas.drawPath(metric.extractPath(d, d + _dash), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedEdge old) => old.colour != colour;
}
