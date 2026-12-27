// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Where a preview would be for a theme that cannot be used: sunken, striped,
/// with the reason.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../providers/theme_gallery.dart';
import 'theme_preview.dart' show kThemePreviewAspect;

class ThemeBrokenPlaceholder extends StatelessWidget {
  const ThemeBrokenPlaceholder({
    super.key,
    required this.broken,
    this.compact = false,
  });

  final ThemeBroken broken;

  /// A thumbnail: the icon alone.
  final bool compact;

  static String reason(ThemeBroken broken) => switch (broken) {
    ThemeBroken.contrast => 'Fails a contrast check.',
    ThemeBroken.unreadable => 'Cannot be read.',
  };

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final icon = Icon(
      AppIcons.warning,
      size: compact ? AppSizes.icon16 : AppSizes.icon20,
      color: tokens.warnText,
    );
    return AspectRatio(
      aspectRatio: kThemePreviewAspect,
      child: CustomPaint(
        painter: _Stripes(tokens.surfaceSunken, tokens.borderSubtle),
        child: Center(
          child: compact
              ? icon
              : Padding(
                  padding: const EdgeInsets.all(AppSpacing.s8),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      spacing: AppSpacing.s8,
                      children: [
                        icon,
                        ExcludeSemantics(
                          child: Text(
                            reason(broken),
                            textAlign: TextAlign.center,
                            style: AppText.caption.copyWith(
                              color: tokens.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
        ),
      ),
    );
  }
}

class _Stripes extends CustomPainter {
  const _Stripes(this.fill, this.line);

  /// Nine apart across the stripes, which run at 45 degrees.
  static const _step = 12.7;

  final Color fill;
  final Color line;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = fill);
    final paint = Paint()
      ..color = line
      ..strokeWidth = 1;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    for (var x = -size.height; x < size.width; x += _step) {
      canvas.drawLine(
        Offset(x, size.height),
        Offset(x + size.height, 0),
        paint,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_Stripes old) => old.fill != fill || old.line != line;
}
